#include "vsthost.h"
#include "vst3.h"
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#else
#include <dlfcn.h>
#endif

enum { MAX_FRAMES = 4096, MAX_BUSES = 16, MAX_CHANNELS = 64, MAX_EDITS = 4096, MAX_SHOWN = 256 };
static const float kRamp = 1.0f / 512; // marche et arrêt : 512 échantillons, 12 millièmes de seconde

static int same(const v3id a, const v3id b) { return memcmp(a, b, sizeof(v3id)) == 0; }

// Les objets qui vivent aussi longtemps que le plugin ne comptent pas leurs références
static uint32_t keep(void *me) { return 1; }

static v3result answer(void *me, const v3id iid, void **object, const v3id mine)
{
    if (object == NULL) return V3_BAD_ARGUMENT;
    *object = same(iid, mine) || same(iid, V3_UNKNOWN) ? me : NULL;
    if (*object == NULL) return V3_NO_INTERFACE;
    ((v3unknown *)me)->t->addRef(me);
    return V3_OK;
}

#define UNKNOWN(object) ((v3unknown *)(object))
#define RELEASE(object) do { if (object) { (object)->t->release(object); (object) = NULL; } } while (0)

static void *ask(void *object, const v3id iid)
{
    void *found = NULL;
    if (object == NULL || UNKNOWN(object)->t->queryInterface(object, iid, &found) != V3_OK) return NULL;
    return found;
}

// ---------------------------------------------------------------------------
// Un flux en mémoire : les réglages du plugin y sont écrits et relus
// ---------------------------------------------------------------------------
typedef struct { const v3stream_table *t; _Atomic uint32_t refs; uint8_t *data; int64_t size, room, at; } Stream;

static v3result streamAsk(void *me, const v3id iid, void **object) { return answer(me, iid, object, V3_STREAM); }
static uint32_t streamKeep(void *me) { return ++((Stream *)me)->refs; }
static uint32_t streamRelease(void *me)
{
    Stream *s = me;
    uint32_t left = --s->refs;
    if (left == 0) { free(s->data); free(s); }
    return left;
}

static v3result streamRead(void *me, void *data, int32_t bytes, int32_t *done)
{
    Stream *s = me;
    int64_t left = s->size - s->at, count = bytes < 0 ? 0 : bytes < left ? bytes : left < 0 ? 0 : left;
    if (count) memcpy(data, s->data + s->at, (size_t)count);
    s->at += count;
    if (done) *done = (int32_t)count;
    return V3_OK;
}

static v3result streamWrite(void *me, void *data, int32_t bytes, int32_t *done)
{
    Stream *s = me;
    if (done) *done = 0;
    if (bytes < 0 || s->at + bytes > 0x7fffffff) return V3_BAD_ARGUMENT;
    if (s->at + bytes > s->room)
    {
        int64_t room = (s->at + bytes) * 2 + 1024;
        uint8_t *more = realloc(s->data, (size_t)room);
        if (more == NULL) return V3_FALSE;
        s->data = more;
        s->room = room;
    }
    if (s->at > s->size) memset(s->data + s->size, 0, (size_t)(s->at - s->size)); // il a sauté par-dessus la fin
    if (bytes) memcpy(s->data + s->at, data, (size_t)bytes);
    s->at += bytes;
    if (s->at > s->size) s->size = s->at;
    if (done) *done = bytes;
    return V3_OK;
}

static v3result streamSeek(void *me, int64_t position, int32_t mode, int64_t *result)
{
    Stream *s = me;
    int64_t at = position + (mode == 1 ? s->at : mode == 2 ? s->size : 0);
    s->at = at < 0 ? 0 : at;
    if (result) *result = s->at;
    return V3_OK;
}

static v3result streamTell(void *me, int64_t *position)
{
    if (position == NULL) return V3_BAD_ARGUMENT;
    *position = ((Stream *)me)->at;
    return V3_OK;
}

static const v3stream_table streamTable = { streamAsk, streamKeep, streamRelease, streamRead, streamWrite, streamSeek, streamTell };

static Stream *newStream(const void *data, int64_t size)
{
    Stream *s = calloc(1, sizeof(*s));
    if (s == NULL) return NULL;
    s->t = &streamTable;
    s->refs = 1;
    if (size > 0) streamWrite(s, (void *)data, (int32_t)size, NULL);
    s->at = 0;
    return s;
}

// ---------------------------------------------------------------------------
// Les messages que les deux moitiés d'un plugin s'envoient : le moteur et la fenêtre.
// Sans eux, un plugin fait avec JUCE ne marche pas.
// ---------------------------------------------------------------------------
typedef struct Attribute { struct Attribute *next; char *id; int kind; int64_t whole; double real; void *data; uint32_t bytes; } Attribute;
typedef struct { const v3attributes_table *t; _Atomic uint32_t refs; Attribute *first; } Attributes;
enum { IsInt = 1, IsFloat, IsString, IsBinary };

static v3result attrAsk(void *me, const v3id iid, void **object) { return answer(me, iid, object, V3_ATTRIBUTES); }
static uint32_t attrKeep(void *me) { return ++((Attributes *)me)->refs; }
static uint32_t attrRelease(void *me)
{
    Attributes *a = me;
    uint32_t left = --a->refs;
    if (left) return left;
    for (Attribute *one = a->first, *next; one; one = next)
    {
        next = one->next;
        free(one->id);
        free(one->data);
        free(one);
    }
    free(a);
    return 0;
}

static Attribute *attrFind(void *me, const char *id, int kind)
{
    if (id) for (Attribute *one = ((Attributes *)me)->first; one; one = one->next)
        if (strcmp(one->id, id) == 0) return kind == 0 || one->kind == kind ? one : NULL;
    return NULL;
}

static v3result attrPut(void *me, const char *id, int kind, int64_t whole, double real, const void *data, uint32_t bytes)
{
    Attributes *a = me;
    if (id == NULL || (bytes && data == NULL)) return V3_BAD_ARGUMENT;
    void *copy = bytes ? malloc(bytes) : NULL;
    if (bytes && copy == NULL) return V3_FALSE;
    if (copy) memcpy(copy, data, bytes);
    Attribute *one = attrFind(me, id, 0);
    if (one == NULL)
    {
        one = calloc(1, sizeof(*one));
        if (one == NULL || (one->id = strdup(id)) == NULL) { free(one); free(copy); return V3_FALSE; }
        one->next = a->first;
        a->first = one;
    }
    free(one->data);
    one->kind = kind;
    one->whole = whole;
    one->real = real;
    one->data = copy;
    one->bytes = bytes;
    return V3_OK;
}

static v3result attrSetInt(void *me, const char *id, int64_t value) { return attrPut(me, id, IsInt, value, 0, NULL, 0); }
static v3result attrGetInt(void *me, const char *id, int64_t *value)
{
    Attribute *one = attrFind(me, id, IsInt);
    if (one && value) *value = one->whole;
    return one ? V3_OK : V3_FALSE;
}
static v3result attrSetFloat(void *me, const char *id, double value) { return attrPut(me, id, IsFloat, 0, value, NULL, 0); }
static v3result attrGetFloat(void *me, const char *id, double *value)
{
    Attribute *one = attrFind(me, id, IsFloat);
    if (one && value) *value = one->real;
    return one ? V3_OK : V3_FALSE;
}
static v3result attrSetString(void *me, const char *id, const v3char *text)
{
    uint32_t length = 0;
    if (text == NULL) return V3_BAD_ARGUMENT;
    while (text[length]) length++;
    return attrPut(me, id, IsString, 0, 0, text, (length + 1) * sizeof(v3char));
}
static v3result attrGetString(void *me, const char *id, v3char *text, uint32_t bytes)
{
    Attribute *one = attrFind(me, id, IsString);
    if (one == NULL || text == NULL || bytes < sizeof(v3char)) return V3_FALSE;
    uint32_t count = (one->bytes < bytes ? one->bytes : bytes) / sizeof(v3char);
    memcpy(text, one->data, count * sizeof(v3char));
    text[count - 1] = 0;
    return V3_OK;
}
static v3result attrSetBinary(void *me, const char *id, const void *data, uint32_t bytes) { return attrPut(me, id, IsBinary, 0, 0, data, bytes); }
static v3result attrGetBinary(void *me, const char *id, const void **data, uint32_t *bytes)
{
    Attribute *one = attrFind(me, id, IsBinary);
    if (one && data) *data = one->data;
    if (bytes) *bytes = one ? one->bytes : 0;
    return one ? V3_OK : V3_FALSE;
}

static const v3attributes_table attrTable = { attrAsk, attrKeep, attrRelease, attrSetInt, attrGetInt, attrSetFloat, attrGetFloat,
                                              attrSetString, attrGetString, attrSetBinary, attrGetBinary };

static Attributes *newAttributes(void)
{
    Attributes *a = calloc(1, sizeof(*a));
    if (a) { a->t = &attrTable; a->refs = 1; }
    return a;
}

typedef struct { const v3message_table *t; _Atomic uint32_t refs; char *id; Attributes *attributes; } Message;

static v3result msgAsk(void *me, const v3id iid, void **object) { return answer(me, iid, object, V3_MESSAGE); }
static uint32_t msgKeep(void *me) { return ++((Message *)me)->refs; }
static uint32_t msgRelease(void *me)
{
    Message *m = me;
    uint32_t left = --m->refs;
    if (left == 0) { attrRelease(m->attributes); free(m->id); free(m); }
    return left;
}
static const char *msgGetId(void *me) { return ((Message *)me)->id; }
static void msgSetId(void *me, const char *id)
{
    char *copy = id ? strdup(id) : NULL;
    free(((Message *)me)->id);
    ((Message *)me)->id = copy;
}
static v3attributes *msgAttributes(void *me) { return (v3attributes *)((Message *)me)->attributes; }

static const v3message_table msgTable = { msgAsk, msgKeep, msgRelease, msgGetId, msgSetId, msgAttributes };

static Message *newMessage(void)
{
    Message *m = calloc(1, sizeof(*m));
    if (m == NULL || (m->attributes = newAttributes()) == NULL) { free(m); return NULL; }
    m->t = &msgTable;
    m->refs = 1;
    return m;
}

// ---------------------------------------------------------------------------
// KSS-X, vu par le plugin
// ---------------------------------------------------------------------------
static v3result hostAsk(void *me, const v3id iid, void **object) { return answer(me, iid, object, V3_HOST); }
static v3result hostName(void *me, v3string name)
{
    static const char text[] = "KSS-X";
    for (int i = 0; i < (int)sizeof(text); i++) name[i] = (v3char)text[i];
    return V3_OK;
}
static v3result hostCreate(void *me, const v3id cid, const v3id iid, void **object)
{
    if (object == NULL) return V3_BAD_ARGUMENT;
    *object = same(cid, V3_MESSAGE) ? (void *)newMessage() : same(cid, V3_ATTRIBUTES) ? (void *)newAttributes() : NULL;
    return *object ? V3_OK : V3_NO_INTERFACE;
}
static const v3host_table hostTable = { hostAsk, keep, keep, hostName, hostCreate };
static v3host application = { &hostTable };

// ---------------------------------------------------------------------------
// Le fichier .vst3
// ---------------------------------------------------------------------------
struct VST_MODULE { VST_MODULE *next; char *path; v3factory *factory; v3factory *factory2; };
static VST_MODULE *modules;

VST_MODULE *VST_open(const char *path, VSTERROR *error, char *detail, int detailSize)
{
    VSTERROR ignored;
    if (error == NULL) error = &ignored;
    *error = VstNotLoaded;
    if (detail && detailSize) detail[0] = 0;
    if (path == NULL) return NULL;
    for (VST_MODULE *m = modules; m; m = m->next) if (strcmp(m->path, path) == 0) { *error = VstOk; return m; }
    
    v3factory *(*getFactory)(void) = NULL;
#ifdef __APPLE__
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)strlen(path), true);
    CFBundleRef bundle = url ? CFBundleCreate(NULL, url) : NULL;
    if (url) CFRelease(url);
    if (bundle == NULL) return NULL;
    CFErrorRef problem = NULL;
    if (!CFBundleLoadExecutableAndReturnError(bundle, &problem))
    {
        if (problem)
        {
            CFStringRef text = CFErrorCopyFailureReason(problem);
            if (text == NULL) text = CFErrorCopyDescription(problem);
            if (text && detail && detailSize && !CFStringGetCString(text, detail, detailSize, kCFStringEncodingUTF8)) detail[0] = 0;
            if (text) CFRelease(text);
            CFRelease(problem);
        }
        CFRelease(bundle);
        return NULL;
    }
    // À partir d'ici, le code du plugin est en place : on ne rend plus jamais le paquet
    bool (*entry)(CFBundleRef) = (bool (*)(CFBundleRef))CFBundleGetFunctionPointerForName(bundle, CFSTR("bundleEntry"));
    getFactory = (v3factory *(*)(void))CFBundleGetFunctionPointerForName(bundle, CFSTR("GetPluginFactory"));
    if (getFactory && entry && !entry(bundle)) { *error = VstRefused; return NULL; }
#else
    // Pour les essais sous Linux
    const char *name = strrchr(path, '/') ? strrchr(path, '/') + 1 : path;
    char file[4096];
    snprintf(file, sizeof(file), "%s/Contents/x86_64-linux/%.*s.so", path, (int)(strlen(name) - (strlen(name) > 5 ? 5 : 0)), name);
    void *library = dlopen(file, RTLD_NOW | RTLD_LOCAL);
    if (library == NULL)
    {
        if (detail && detailSize) snprintf(detail, (size_t)detailSize, "%s", dlerror());
        return NULL;
    }
    int (*entry)(void *) = (int (*)(void *))dlsym(library, "ModuleEntry");
    getFactory = (v3factory *(*)(void))dlsym(library, "GetPluginFactory");
    if (getFactory && entry && !entry(library)) { *error = VstRefused; return NULL; }
#endif
    v3factory *factory = getFactory ? getFactory() : NULL;
    if (factory == NULL) { *error = VstNotVst3; return NULL; }
    
    VST_MODULE *m = calloc(1, sizeof(*m));
    if (m == NULL || (m->path = strdup(path)) == NULL) { free(m); return NULL; }
    m->factory = factory;
    m->factory2 = ask(factory, V3_FACTORY2);
    v3factory *factory3 = ask(factory, V3_FACTORY3);
    if (factory3) factory3->t->setHostContext(factory3, UNKNOWN(&application));
    RELEASE(factory3);
    m->next = modules;
    modules = m;
    *error = VstOk;
    return m;
}

int VST_effects(VST_MODULE *module, VST_CLASS *list, int most)
{
    int found = 0, count = module->factory->t->countClasses(module->factory);
    for (int i = 0; i < count && found < most; i++)
    {
        v3classinfo2 info;
        memset(&info, 0, sizeof(info));
        if (module->factory2 == NULL || module->factory2->t->getClassInfo2(module->factory2, i, &info) != V3_OK)
        {
            memset(&info, 0, sizeof(info));
            if (module->factory->t->getClassInfo(module->factory, i, (v3classinfo *)&info) != V3_OK) continue;
        }
        info.category[sizeof(info.category) - 1] = info.subCategories[sizeof(info.subCategories) - 1] = 0;
        if (strcmp(info.category, "Audio Module Class")) continue; // la fenêtre d'un plugin est une classe à part
        if (strstr(info.subCategories, "Instrument") && !strstr(info.subCategories, "Fx")) continue;
        memcpy(list[found].id, info.cid, sizeof(v3id));
        snprintf(list[found].name, sizeof(list[found].name), "%.63s", info.name);
        snprintf(list[found].vendor, sizeof(list[found].vendor), "%.63s", info.vendor);
        found++;
    }
    return found;
}

// ---------------------------------------------------------------------------
// Un plugin qui tourne
// ---------------------------------------------------------------------------
typedef struct { const v3queue_table *t; uint32_t id; int32_t points; double value; } Queue;
typedef struct { const v3changes_table *t; Queue *queues; int32_t count, most; } Changes;
typedef struct { uint32_t id; double value; } Edit;
typedef struct { const v3handler_table *t; VSTHOST *host; } Handler;
typedef struct { const v3frame_table *t; VSTHOST *host; } Frame;

struct VSTHOST {
    v3component  *component;
    v3processor  *processor;
    v3controller *controller;
    int           separate;      // la fenêtre est un objet à part
    v3connection *wires[2];
    Handler       handler;
    Frame         frame;
    
    pthread_mutex_t lock;        // tenu pendant un calcul, ou pendant qu'on arrête le plugin
    pthread_mutex_t editLock;    // tenu un instant, pour les valeurs seulement
    double        rate;
    int           offline, active;
    _Atomic int   on;
    float         mix;           // 0 : son d'origine, 1 : son du plugin
    _Atomic int   dry;
    _Atomic int   unread;        // des réglages donnés par VST_set_state, que le moteur n'a pas encore pris
    
    Edit          edits[MAX_EDITS];  _Atomic int editCount;   // de la fenêtre vers le moteur
    Edit          shown[MAX_SHOWN];  _Atomic int shownCount;  // du moteur vers la fenêtre
    Queue         inQueues[MAX_EDITS], outQueues[MAX_SHOWN];
    Changes       inChanges, outChanges;
    v3events      inEvents, outEvents;
    
    int           inputCount, outputCount;
    v3buffers     inputs[MAX_BUSES], outputs[MAX_BUSES];
    float        *channels[2 * MAX_CHANNELS];         // les adresses des tampons, entrées puis sorties
    float         spare[2 * MAX_CHANNELS][MAX_FRAMES];
    v3context     context;
    
    _Atomic int   restart;       // ce que le plugin a demandé
    v3view       *view;
    VST_RESIZE    resize;
    void         *resizeContext;
};

// --- Les valeurs qui changent ---
static v3result queueAsk(void *me, const v3id iid, void **object) { return answer(me, iid, object, V3_QUEUE); }
static uint32_t queueId(void *me) { return ((Queue *)me)->id; }
static int32_t  queuePoints(void *me) { return ((Queue *)me)->points; }
static v3result queueGet(void *me, int32_t index, int32_t *offset, double *value)
{
    if (index < 0 || index >= ((Queue *)me)->points) return V3_BAD_ARGUMENT;
    if (offset) *offset = 0;
    if (value) *value = ((Queue *)me)->value;
    return V3_OK;
}
static v3result queueAdd(void *me, int32_t offset, double value, int32_t *index) // la dernière valeur suffit
{
    ((Queue *)me)->value = value;
    ((Queue *)me)->points = 1;
    if (index) *index = 0;
    return V3_OK;
}
static const v3queue_table queueTable = { queueAsk, keep, keep, queueId, queuePoints, queueGet, queueAdd };

static v3result changesAsk(void *me, const v3id iid, void **object) { return answer(me, iid, object, V3_CHANGES); }
static int32_t  changesCount(void *me) { return ((Changes *)me)->count; }
static v3queue *changesGet(void *me, int32_t index)
{
    Changes *c = me;
    return index >= 0 && index < c->count ? (v3queue *)&c->queues[index] : NULL;
}
static v3queue *changesAdd(void *me, const uint32_t *id, int32_t *index)
{
    Changes *c = me;
    int32_t i = 0;
    if (id == NULL) return NULL;
    while (i < c->count && c->queues[i].id != *id) i++;
    if (i == c->most) return NULL;
    if (i == c->count) c->queues[c->count++] = (Queue){ &queueTable, *id, 0, 0 };
    if (index) *index = i;
    return (v3queue *)&c->queues[i];
}
static const v3changes_table changesTable = { changesAsk, keep, keep, changesCount, changesGet, changesAdd };

// --- Les notes : aucune ---
static v3result eventsAsk(void *me, const v3id iid, void **object) { return answer(me, iid, object, V3_EVENTS); }
static int32_t  eventsCount(void *me) { return 0; }
static v3result eventsGet(void *me, int32_t index, void *event) { return V3_BAD_ARGUMENT; }
static v3result eventsAdd(void *me, void *event) { return V3_OK; }
static const v3events_table eventsTable = { eventsAsk, keep, keep, eventsCount, eventsGet, eventsAdd };

// Une seule valeur par réglage : la dernière. À appeler avec editLock.
static void put(Edit *list, _Atomic int *count, int most, uint32_t id, double value)
{
    for (int i = *count - 1; i >= 0; i--) if (list[i].id == id) { list[i].value = value; return; }
    if (*count < most) list[(*count)++] = (Edit){ id, value };
}

// --- Ce que la fenêtre du plugin nous dit ---
static v3result handlerAsk(void *me, const v3id iid, void **object) { return answer(me, iid, object, V3_HANDLER); }
static v3result handlerBegin(void *me, uint32_t id) { return V3_OK; }
static v3result handlerEnd(void *me, uint32_t id) { return V3_OK; }
static v3result handlerEdit(void *me, uint32_t id, double value)
{
    VSTHOST *host = ((Handler *)me)->host;
    pthread_mutex_lock(&host->editLock);
    put(host->edits, &host->editCount, MAX_EDITS, id, value);
    pthread_mutex_unlock(&host->editLock);
    return V3_OK;
}
static v3result handlerRestart(void *me, int32_t flags)
{
    atomic_fetch_or(&((Handler *)me)->host->restart, flags);
    return V3_OK;
}
static const v3handler_table handlerTable = { handlerAsk, keep, keep, handlerBegin, handlerEdit, handlerEnd, handlerRestart };

static v3result frameAsk(void *me, const v3id iid, void **object) { return answer(me, iid, object, V3_PLUG_FRAME); }
static v3result frameResize(void *me, void *view, v3rect *size)
{
    VSTHOST *host = ((Frame *)me)->host;
    if (size == NULL || view == NULL || host->resize == NULL) return V3_BAD_ARGUMENT;
    v3rect wanted = *size;
    host->resize(host->resizeContext, wanted.right - wanted.left, wanted.bottom - wanted.top);
    ((v3view *)view)->t->onSize(view, &wanted);
    return V3_OK;
}
static const v3frame_table frameTable = { frameAsk, keep, keep, frameResize };

// ---------------------------------------------------------------------------
// Les entrées et les sorties : stéréo si le plugin veut bien, sinon ce qu'il propose
// ---------------------------------------------------------------------------
static int countBuses(VSTHOST *host, int direction, v3buffers *buses, float **addresses, float (*room)[MAX_FRAMES])
{
    int count = host->component->t->getBusCount(host->component, V3_AUDIO, direction), used = 0;
    if (count < 1 || count > MAX_BUSES) return 0;
    for (int i = 0; i < count; i++)
    {
        v3bus info;
        memset(&info, 0, sizeof(info));
        if (host->component->t->getBusInfo(host->component, V3_AUDIO, direction, i, &info) != V3_OK) return 0;
        if (info.channels < 0 || used + info.channels > MAX_CHANNELS) return 0;
        buses[i].channels = info.channels;
        buses[i].silence = 0;
        buses[i].buffers = addresses + used;
        for (int c = 0; c < info.channels; c++, used++) addresses[used] = room[used];
        host->component->t->activateBus(host->component, V3_AUDIO, direction, i, i == 0);
    }
    return buses[0].channels > 0 ? count : 0;
}

static int start(VSTHOST *host)
{
    v3component *component = host->component;
    v3processor *processor = host->processor;
    int ins = component->t->getBusCount(component, V3_AUDIO, V3_INPUT), outs = component->t->getBusCount(component, V3_AUDIO, V3_OUTPUT);
    if (ins < 1 || outs < 1 || ins > MAX_BUSES || outs > MAX_BUSES) return 0;
    
    uint64_t in[MAX_BUSES] = { 0 }, out[MAX_BUSES] = { 0 };
    for (int i = 0; i < ins; i++)  processor->t->getBusArrangement(processor, V3_INPUT, i, &in[i]);
    for (int i = 0; i < outs; i++) processor->t->getBusArrangement(processor, V3_OUTPUT, i, &out[i]);
    if (in[0] != V3_STEREO || out[0] != V3_STEREO)
    {
        in[0] = out[0] = V3_STEREO;
        processor->t->setBusArrangements(processor, in, ins, out, outs); // s'il refuse, il garde les siennes
    }
    
    v3setup setup = { host->offline ? V3_OFFLINE : V3_REALTIME, 0, MAX_FRAMES, host->rate };
    if (processor->t->setupProcessing(processor, &setup) > V3_OK && processor->t->canProcessSampleSize(processor, 0) != V3_OK) return 0;
    host->inputCount  = countBuses(host, V3_INPUT, host->inputs, host->channels, host->spare);
    host->outputCount = countBuses(host, V3_OUTPUT, host->outputs, host->channels + MAX_CHANNELS, host->spare + MAX_CHANNELS);
    if (host->inputCount == 0 || host->outputCount == 0) return 0;
    v3result result = component->t->setActive(component, 1);
    if (result != V3_OK && result != 3) return 0; // 3 : « pas prévu »
    processor->t->setProcessing(processor, 1); // certains répondent « pas prévu » : sans gravité
    host->context.rate = host->rate;
    host->active = 1;
    return 1;
}

static void stop(VSTHOST *host)
{
    if (!host->active) return;
    host->active = 0;
    host->processor->t->setProcessing(host->processor, 0);
    host->component->t->setActive(host->component, 0);
}

static void copyState(VSTHOST *host) // la fenêtre part des valeurs du moteur
{
    Stream *state = newStream(NULL, 0);
    if (state == NULL) return;
    if (host->controller && host->component->t->getState(host->component, (v3stream *)state) == V3_OK)
    {
        state->at = 0;
        host->controller->t->setComponentState(host->controller, (v3stream *)state);
    }
    streamRelease(state);
}

VSTHOST *VST_new(VST_MODULE *module, const uint8_t id[16], double rate, int offline, VSTERROR *error)
{
    VSTERROR ignored;
    if (error == NULL) error = &ignored;
    *error = VstRefused;
    VSTHOST *host = calloc(1, sizeof(*host));
    if (host == NULL) return NULL;
    pthread_mutex_init(&host->lock, NULL);
    pthread_mutex_init(&host->editLock, NULL);
    host->handler   = (Handler){ &handlerTable, host };
    host->frame     = (Frame){ &frameTable, host };
    host->inChanges  = (Changes){ &changesTable, host->inQueues, 0, MAX_EDITS };
    host->outChanges = (Changes){ &changesTable, host->outQueues, 0, MAX_SHOWN };
    host->inEvents.t = host->outEvents.t = &eventsTable;
    host->rate = rate;
    host->offline = offline;
    host->on = 1;
    host->dry = 1;
    
    v3factory *factory = module->factory;
    v3component *component = NULL;
    if (factory->t->createInstance(factory, id, V3_COMPONENT, (void **)&component) != V3_OK || component == NULL) goto failed;
    if (component->t->initialize(component, UNKNOWN(&application)) != V3_OK) { RELEASE(component); goto failed; }
    host->component = component;
    host->processor = ask(component, V3_PROCESSOR);
    if (host->processor == NULL) { *error = VstNoEffect; goto failed; }
    
    host->controller = ask(component, V3_CONTROLLER);
    if (host->controller == NULL)
    {
        v3id cid;
        v3controller *controller = NULL;
        if (component->t->getControllerClassId(component, cid) == V3_OK &&
            factory->t->createInstance(factory, cid, V3_CONTROLLER, (void **)&controller) == V3_OK && controller)
        {
            if (controller->t->initialize(controller, UNKNOWN(&application)) == V3_OK) { host->controller = controller; host->separate = 1; }
            else RELEASE(controller);
        }
    }
    if (host->controller)
    {
        host->controller->t->setComponentHandler(host->controller, (v3handler *)&host->handler);
        if (host->separate)
        {
            host->wires[0] = ask(component, V3_CONNECTION);
            host->wires[1] = ask(host->controller, V3_CONNECTION);
            if (host->wires[0] && host->wires[1])
            {
                host->wires[0]->t->connect(host->wires[0], host->wires[1]);
                host->wires[1]->t->connect(host->wires[1], host->wires[0]);
            }
        }
        copyState(host);
    }
    if (component->t->getBusCount(component, V3_AUDIO, V3_INPUT) < 1 || component->t->getBusCount(component, V3_AUDIO, V3_OUTPUT) < 1)
        { *error = VstNoEffect; goto failed; }
    if (!start(host)) goto failed;
    *error = VstOk;
    return host;
    
failed:
    VST_delete(host);
    return NULL;
}

void VST_delete(VSTHOST *host)
{
    if (host == NULL) return;
    VST_close_view(host);
    if (host->component)
    {
        stop(host);
        if (host->wires[0] && host->wires[1])
        {
            host->wires[0]->t->disconnect(host->wires[0], host->wires[1]);
            host->wires[1]->t->disconnect(host->wires[1], host->wires[0]);
        }
        RELEASE(host->wires[0]);
        RELEASE(host->wires[1]);
        if (host->controller) host->controller->t->setComponentHandler(host->controller, NULL);
        if (host->controller && host->separate) host->controller->t->terminate(host->controller);
        host->component->t->terminate(host->component);
        RELEASE(host->controller);
        RELEASE(host->processor);
        RELEASE(host->component);
    }
    pthread_mutex_destroy(&host->lock);
    pthread_mutex_destroy(&host->editLock);
    free(host);
}

static void restart(VSTHOST *host) // pendant ce temps, le son d'origine passe
{
    pthread_mutex_lock(&host->lock);
    stop(host);
    start(host);
    host->mix = 0;
    pthread_mutex_unlock(&host->lock);
}

void VST_reset(VSTHOST *host)
{
    if (host == NULL) return;
    restart(host);
    if (host->on) VST_set_on(host, 1, 1);
}

void VST_set_rate(VSTHOST *host, double rate)
{
    if (host == NULL || rate < 8000 || rate == host->rate) return;
    host->rate = rate;
    restart(host);
}

// ---------------------------------------------------------------------------
// Le son
// ---------------------------------------------------------------------------
static int run(VSTHOST *host, int frames) // avec lock
{
    // Les nouveaux réglages. Si la fenêtre y touche à cet instant, ils attendent le bloc suivant.
    host->inChanges.count = host->outChanges.count = 0;
    if (pthread_mutex_trylock(&host->editLock) == 0)
    {
        for (int i = 0; i < host->editCount; i++) host->inQueues[i] = (Queue){ &queueTable, host->edits[i].id, 1, host->edits[i].value };
        host->inChanges.count = host->editCount;
        host->editCount = 0;
        pthread_mutex_unlock(&host->editLock);
    }
    
    // Un MSX n'a pas de tempo à annoncer : 120 à la noire, à quatre temps
    v3context *c = &host->context;
    c->state = V3_PLAYING | V3_HAS_QUARTERS | V3_HAS_TEMPO | V3_HAS_BAR | V3_HAS_SIGNATURE | V3_HAS_CONTINUOUS;
    c->continuous = c->position;
    c->tempo = 120;
    c->numerator = c->denominator = 4;
    c->quarters = (double)c->position / c->rate * 2;
    c->bar = floor(c->quarters / 4) * 4;
    
    v3process data = { host->offline ? V3_OFFLINE : V3_REALTIME, 0, frames, host->inputCount, host->outputCount, host->inputs, host->outputs,
                       (v3changes *)&host->inChanges, (v3changes *)&host->outChanges, &host->inEvents, &host->outEvents, c };
    for (int i = 0; i < host->inputCount; i++)  host->inputs[i].silence = 0;
    for (int i = 0; i < host->outputCount; i++) host->outputs[i].silence = 0;
    int ok = host->processor->t->process(host->processor, &data) == V3_OK;
    c->position += frames;
    host->unread = 0;
    
    if (host->outChanges.count && pthread_mutex_trylock(&host->editLock) == 0)
    {
        for (int i = 0; i < host->outChanges.count; i++)
            if (host->outQueues[i].points) put(host->shown, &host->shownCount, MAX_SHOWN, host->outQueues[i].id, host->outQueues[i].value);
        pthread_mutex_unlock(&host->editLock);
    }
    return ok;
}

void VST_process(VSTHOST *host, float *left, float *right, int step, int frames)
{
    if (host == NULL || left == NULL || right == NULL || pthread_mutex_trylock(&host->lock)) return; // il redémarre : son d'origine
    while (frames > 0 && host->active)
    {
        int on = host->on, count = frames < MAX_FRAMES ? frames : MAX_FRAMES;
        if (!on && host->mix <= 0) break;
        
        int ins = host->inputs[0].channels, outs = host->outputs[0].channels;
        float **in = host->inputs[0].buffers, **out = host->outputs[0].buffers;
        for (int i = 0; i < count; i++) in[0][i] = ins > 1 ? left[i * step] : (left[i * step] + right[i * step]) * 0.5f;
        if (ins > 1) for (int i = 0; i < count; i++) in[1][i] = right[i * step];
        for (int c = 2; c < ins; c++) memset(in[c], 0, (size_t)count * sizeof(float));
        for (int c = 0; c < outs; c++) memset(out[c], 0, (size_t)count * sizeof(float));
        
        if (run(host, count))
        {
            const float *wetLeft = out[0], *wetRight = out[outs > 1 ? 1 : 0];
            for (int i = 0; i < count; i++)
            {
                float mix = host->mix + (on ? kRamp : -kRamp), l = wetLeft[i], r = wetRight[i];
                host->mix = mix = mix < 0 ? 0 : mix > 1 ? 1 : mix;
                if (!isfinite(l)) l = 0; // jamais un calcul raté vers les haut-parleurs
                if (!isfinite(r)) r = 0;
                left[i * step]  += (l - left[i * step]) * mix;
                right[i * step] += (r - right[i * step]) * mix;
            }
        }
        left += count * step;
        right += count * step;
        frames -= count;
    }
    host->dry = host->mix <= 0;
    pthread_mutex_unlock(&host->lock);
}

void VST_set_on(VSTHOST *host, int on, int now)
{
    if (host == NULL) return;
    host->on = on;
    if (!now) return;
    pthread_mutex_lock(&host->lock);
    host->mix = on ? 1 : 0;
    host->dry = !on;
    pthread_mutex_unlock(&host->lock);
}

int VST_is_dry(VSTHOST *host) { return host == NULL || host->dry; }

// ---------------------------------------------------------------------------
// Les réglages : ceux du moteur, puis ceux de la fenêtre
// ---------------------------------------------------------------------------
static const char kMark[4] = { 'K', 'V', 'S', '1' };

// Un plugin ne prend ses réglages qu'en calculant. En pause rien ne calcule : on lui donne un court silence.
static void flush(VSTHOST *host)
{
    for (int i = 0; i < 6 && (host->editCount || host->unread); i++) usleep(5000); // si la musique joue, elle s'en charge
    pthread_mutex_lock(&host->lock);
    if (host->active && (host->editCount || host->unread))
    {
        for (int i = 0; i < host->inputCount; i++)
            for (int c = 0; c < host->inputs[i].channels; c++) memset(host->inputs[i].buffers[c], 0, 64 * sizeof(float));
        run(host, 64);
    }
    pthread_mutex_unlock(&host->lock);
}

void *VST_get_state(VSTHOST *host, int *size)
{
    if (host == NULL) return NULL;
    flush(host);
    Stream *parts[2] = { newStream(NULL, 0), newStream(NULL, 0) };
    uint8_t *data = NULL;
    if (parts[0] && parts[1] && host->component->t->getState(host->component, (v3stream *)parts[0]) == V3_OK)
    {
        if (!host->controller || host->controller->t->getState(host->controller, (v3stream *)parts[1]) != V3_OK) parts[1]->size = 0;
        int64_t total = 12 + parts[0]->size + parts[1]->size;
        if (total < 0x7fffffff && (data = malloc((size_t)total)))
        {
            uint32_t sizes[2] = { (uint32_t)parts[0]->size, (uint32_t)parts[1]->size };
            memcpy(data, kMark, 4);
            memcpy(data + 4, sizes, 8);
            if (sizes[0]) memcpy(data + 12, parts[0]->data, sizes[0]);
            if (sizes[1]) memcpy(data + 12 + sizes[0], parts[1]->data, sizes[1]);
            *size = (int)total;
        }
    }
    for (int i = 0; i < 2; i++) if (parts[i]) streamRelease(parts[i]);
    return data;
}

int VST_set_state(VSTHOST *host, const void *data, int size)
{
    uint32_t sizes[2];
    if (host == NULL || data == NULL || size < 12 || memcmp(data, kMark, 4)) return 0;
    memcpy(sizes, (const uint8_t *)data + 4, 8);
    if ((uint64_t)sizes[0] + sizes[1] + 12 != (uint64_t)size) return 0;
    
    pthread_mutex_lock(&host->editLock); // ce qui attendait est dépassé
    host->editCount = 0;
    pthread_mutex_unlock(&host->editLock);
    
    Stream *state = newStream((const uint8_t *)data + 12, sizes[0]);
    if (state == NULL) return 0;
    host->component->t->setState(host->component, (v3stream *)state);
    if (host->controller)
    {
        state->at = 0;
        host->controller->t->setComponentState(host->controller, (v3stream *)state);
        Stream *more = sizes[1] ? newStream((const uint8_t *)data + 12 + sizes[0], sizes[1]) : NULL;
        if (more)
        {
            host->controller->t->setState(host->controller, (v3stream *)more);
            streamRelease(more);
        }
    }
    streamRelease(state);
    host->unread = 1;
    return 1;
}

void VST_idle(VSTHOST *host)
{
    if (host == NULL) return;
    Edit shown[MAX_SHOWN];
    pthread_mutex_lock(&host->editLock);
    int count = host->shownCount;
    memcpy(shown, host->shown, (size_t)count * sizeof(Edit));
    host->shownCount = 0;
    pthread_mutex_unlock(&host->editLock);
    if (host->controller) for (int i = 0; i < count; i++) host->controller->t->setParamNormalized(host->controller, shown[i].id, shown[i].value);
    
    if (atomic_exchange(&host->restart, 0) & (V3_RELOAD | V3_IO_CHANGED | V3_LATENCY_CHANGED)) restart(host);
}

// ---------------------------------------------------------------------------
// La fenêtre du plugin
// ---------------------------------------------------------------------------
static const char kView[] = "NSView";

int VST_open_view(VSTHOST *host, void *parent, VST_RESIZE resize, void *context, int *width, int *height)
{
    if (host == NULL || host->controller == NULL) return 0;
    VST_close_view(host);
    v3view *view = host->controller->t->createView(host->controller, "editor");
    if (view == NULL) return 0;
    if (view->t->isPlatformTypeSupported(view, kView) != V3_OK) { view->t->release(view); return 0; }
    
    // La taille d'abord : certains plugins dessinent dès qu'on les attache
    v3rect size = { 0, 0, 0, 0 };
    host->view = view;
    host->resize = resize;
    host->resizeContext = context;
    view->t->setFrame(view, (v3frame *)&host->frame);
    if (view->t->getSize(view, &size) == V3_OK && size.right > size.left && size.bottom > size.top)
        resize(context, size.right - size.left, size.bottom - size.top);
    if (view->t->attached(view, parent, kView) != V3_OK)
    {
        host->view = NULL;
        view->t->setFrame(view, NULL);
        view->t->release(view);
        return 0;
    }
    if (view->t->getSize(view, &size) != V3_OK || size.right <= size.left || size.bottom <= size.top) size = (v3rect){ 0, 0, 400, 300 };
    *width = size.right - size.left;
    *height = size.bottom - size.top;
    return 1;
}

void VST_close_view(VSTHOST *host)
{
    if (host == NULL || host->view == NULL) return;
    v3view *view = host->view;
    host->view = NULL;
    view->t->setFrame(view, NULL);
    view->t->removed(view);
    view->t->release(view);
}

int VST_view_resizes(VSTHOST *host)
{
    return host && host->view && host->view->t->canResize(host->view) == V3_OK;
}

void VST_fit_view(VSTHOST *host, int *width, int *height)
{
    if (host == NULL || host->view == NULL) return;
    v3rect size = { 0, 0, *width, *height };
    if (host->view->t->checkSizeConstraint(host->view, &size) != V3_OK) return;
    if (size.right > size.left) *width = size.right - size.left;
    if (size.bottom > size.top) *height = size.bottom - size.top;
}

void VST_size_view(VSTHOST *host, int width, int height)
{
    v3rect size = { 0, 0, width, height };
    if (host && host->view) host->view->t->onSize(host->view, &size);
}
