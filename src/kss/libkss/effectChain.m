#import "effectChain.h"
#import "parametricEQ.h"
#include <pthread.h>
#include <unistd.h>

static const float kRamp = 1.0f / 512; // marche et arrêt : 512 échantillons, 12 millièmes de seconde

// ---------------------------------------------------------------------------
// Une Audio Unit
// ---------------------------------------------------------------------------
static OSStatus feedUnit(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                         UInt32 bus, UInt32 frames, AudioBufferList *data)
{
    CHAIN_UNIT *u = (CHAIN_UNIT *)context;
    AudioBuffer *buffers = data->mBuffers;
    for (UInt32 i = 0; i < 2 && i < data->mNumberBuffers; i++) memcpy(buffers[i].mData, u->in[i], frames * sizeof(float));
    return noErr;
}

// Certaines Audio Units récentes vivent dans leur propre programme, et ne s'ouvrent qu'en différé
static BOOL openUnit(AudioComponent component, AudioUnit *unit)
{
#ifdef __APPLE__
    AudioComponentDescription found;
    if (AudioComponentGetDescription(component, &found) == noErr && (found.componentFlags & kAudioComponentFlag_RequiresAsyncInstantiation))
    {
        static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
        __block AudioComponentInstance made = NULL;
        __block BOOL done = NO, late = NO;
        AudioComponentInstantiate(component, 0, ^(AudioComponentInstance instance, OSStatus error) { // sur un fil quelconque
            pthread_mutex_lock(&lock);
            if (!late) made = instance;
            else if (instance) AudioComponentInstanceDispose(instance); // on ne l'attendait plus
            done = YES;
            pthread_mutex_unlock(&lock);
        });
        for (int i = 0; i < 200; i++) // dix secondes au plus
        {
            pthread_mutex_lock(&lock);
            BOOL ready = done;
            if (i == 199 && !done) late = YES;
            pthread_mutex_unlock(&lock);
            if (ready) break;
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
            usleep(40000);
        }
        *unit = made;
        return made != NULL;
    }
#endif
    return AudioComponentInstanceNew(component, unit) == noErr;
}

static BOOL prepare(CHAIN_UNIT *u, ChainKind kind, const AudioComponentDescription *which, double rate, BOOL offline)
{
    AudioComponentDescription reverb = { kAudioUnitType_Effect, kAudioUnitSubType_Reverb2, kAudioUnitManufacturer_Apple, 0, 0 };
    AudioComponentDescription description = kind == ChainEQ ? eqDescription() : kind == ChainReverb || which == NULL ? reverb : *which;
    AudioComponent component = AudioComponentFindNext(NULL, &description);
    if (component == NULL || !openUnit(component, &u->unit)) return NO;
    if (kind == ChainEQ && eqPrepare(u->unit) != noErr) return NO;
    
    AudioStreamBasicDescription format;
    memset(&format, 0, sizeof(format));
    format.mSampleRate       = rate;
    format.mFormatID         = kAudioFormatLinearPCM;
    format.mFormatFlags      = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved;
    format.mChannelsPerFrame = 2;
    format.mBitsPerChannel   = 32;
    format.mBytesPerFrame    = sizeof(Float32);
    format.mFramesPerPacket  = 1;
    format.mBytesPerPacket   = sizeof(Float32);
    AURenderCallbackStruct input = { feedUnit, u };
    UInt32 frames = CHAIN_FRAMES, late = 1;
    if (offline) AudioUnitSetProperty(u->unit, kAudioUnitProperty_OfflineRender, kAudioUnitScope_Global, 0, &late, sizeof(late)); // toutes ne connaissent pas
    return AudioUnitSetProperty(u->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format, sizeof(format)) == noErr &&
           AudioUnitSetProperty(u->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &format, sizeof(format)) == noErr &&
           AudioUnitSetProperty(u->unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &frames, sizeof(frames)) == noErr &&
           AudioUnitSetProperty(u->unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &input, sizeof(input)) == noErr &&
           AudioUnitInitialize(u->unit) == noErr;
}

CHAIN_UNIT *CHAIN_new_unit(ChainKind kind, const AudioComponentDescription *which, double rate, BOOL offline)
{
    CHAIN_UNIT *u = calloc(1, sizeof(*u));
    if (u == NULL || prepare(u, kind, which, rate, offline)) return u;
    NSLog(@"Chaîne : l'Audio Unit ne démarre pas (sorte %d)", (int)kind);
    CHAIN_delete_unit(u);
    return NULL;
}

void CHAIN_delete_unit(CHAIN_UNIT *u)
{
    if (u == NULL) return;
    if (u->unit)
    {
        AudioUnitUninitialize(u->unit);
        AudioComponentInstanceDispose(u->unit);
    }
    free(u);
}

NSData *CHAIN_unit_state(CHAIN_UNIT *u)
{
    CFPropertyListRef list = NULL;
    UInt32 size = sizeof(list);
    if (u == NULL || AudioUnitGetProperty(u->unit, kAudioUnitProperty_ClassInfo, kAudioUnitScope_Global, 0, &list, &size) != noErr || list == NULL) return nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:(__bridge id)list format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    CFRelease(list);
    return data;
}

void CHAIN_set_unit_state(CHAIN_UNIT *u, NSData *state)
{
    id list = state && u ? [NSPropertyListSerialization propertyListWithData:state options:NSPropertyListImmutable format:NULL error:NULL] : nil;
    CFPropertyListRef value = (__bridge CFPropertyListRef)list;
    if (value) AudioUnitSetProperty(u->unit, kAudioUnitProperty_ClassInfo, kAudioUnitScope_Global, 0, &value, sizeof(value));
}

// Le résultat reste dans u->out. NO : l'unité a échoué, le son passe sans elle.
static BOOL runUnit(CHAIN_UNIT *u, const float *left, const float *right, int frames)
{
    // AudioBufferList n'a de place que pour un tampon ; il en faut deux
    char room[sizeof(AudioBufferList) + sizeof(AudioBuffer)] __attribute__((aligned(16)));
    AudioBufferList *buffers = (AudioBufferList *)room;
    AudioBuffer *side = buffers->mBuffers;
    buffers->mNumberBuffers = 2;
    for (int i = 0; i < 2; i++)
    {
        side[i].mNumberChannels = 1;
        side[i].mDataByteSize = (UInt32)frames * sizeof(float);
        side[i].mData = u->out[i];
    }
    u->in[0] = left;
    u->in[1] = right;
    AudioTimeStamp time;
    memset(&time, 0, sizeof(time));
    time.mFlags = kAudioTimeStampSampleTimeValid;
    time.mSampleTime = u->time; // une unité à qui on redonne la même heure rejouerait le bloc d'avant
    u->time += frames;
    AudioUnitRenderActionFlags flags = 0;
    if (AudioUnitRender(u->unit, &flags, &time, 0, (UInt32)frames, buffers) != noErr) return NO;
    for (int i = 0; i < 2; i++) if (side[i].mData != u->out[i]) memcpy(u->out[i], side[i].mData, (size_t)frames * sizeof(float)); // elle peut rendre ses propres tampons
    return YES;
}

// ---------------------------------------------------------------------------
// La chaîne
// ---------------------------------------------------------------------------
static void runSlots(CHAIN *chain, float *left, float *right, int frames)
{
    for (int s = 0; s < chain->count; s++)
    {
        CHAIN_SLOT *slot = &chain->slots[s];
        if (slot->kind == ChainVST) { VST_process(slot->vst, left, right, 1, frames); continue; } // il a son propre fondu
        if (slot->unit == NULL || (!slot->on && slot->mix <= 0)) continue;
        
        BOOL ok = runUnit(slot->unit, left, right, frames);
        const float *l = slot->unit->out[0], *r = slot->unit->out[1];
        for (int i = 0; i < frames; i++)
        {
            float mix = slot->mix + (slot->on ? kRamp : -kRamp);
            slot->mix = mix = mix < 0 ? 0 : mix > 1 ? 1 : mix;
            if (!ok) continue;
            left[i]  = mix == 1 ? l[i] : left[i] + (l[i] - left[i]) * mix;
            right[i] = mix == 1 ? r[i] : right[i] + (r[i] - right[i]) * mix;
        }
        if (slot->mix <= 0) AudioUnitReset(slot->unit->unit, kAudioUnitScope_Global, 0); // au retour, pas de vieil écho
    }
}

void CHAIN_process(CHAIN *chain, float *left, float *right, int step, int frames)
{
    if (chain == NULL || chain->count == 0) return;
    while (frames > 0)
    {
        int count = frames < CHAIN_FRAMES ? frames : CHAIN_FRAMES;
        if (step == 1) runSlots(chain, left, right, count);
        else
        {
            for (int i = 0; i < count; i++) { chain->room[0][i] = left[i * step]; chain->room[1][i] = right[i * step]; }
            runSlots(chain, chain->room[0], chain->room[1], count);
            for (int i = 0; i < count; i++) { left[i * step] = chain->room[0][i]; right[i * step] = chain->room[1][i]; }
        }
        left += count * step;
        right += count * step;
        frames -= count;
    }
}

void CHAIN_reset(CHAIN *chain)
{
    for (int s = 0; chain && s < chain->count; s++)
    {
        if (chain->slots[s].kind == ChainVST) VST_reset(chain->slots[s].vst);
        else if (chain->slots[s].unit) AudioUnitReset(chain->slots[s].unit->unit, kAudioUnitScope_Global, 0);
    }
}
