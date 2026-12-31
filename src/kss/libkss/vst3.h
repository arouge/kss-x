// Ce qu'il faut de l'interface VST3 pour accueillir un effet, en C.
// Les structures et les identifiants viennent du kit VST 3.8 de Steinberg : l'ordre des fonctions compte, n'y touche pas.
//
// MIT License
// Copyright (c) 2026, Steinberg Media Technologies GmbH
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
// documentation files (the "Software"), to deal in the Software without restriction, including without limitation the
// rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit
// persons to whom the Software is furnished to do so, subject to the following conditions:
// The above copyright notice and this permission notice shall be included in all copies or substantial portions of the
// Software.
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
// WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
// COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
// OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
//
// VST est une marque de Steinberg Media Technologies GmbH.

#ifndef VST3_H
#define VST3_H

#include <stdint.h>

typedef int32_t v3result; // 0 : d'accord
enum { V3_OK = 0, V3_NO_INTERFACE = -1, V3_FALSE = 1, V3_BAD_ARGUMENT = 2 };

typedef uint8_t  v3id[16];
typedef uint16_t v3char;       // UTF-16
typedef v3char   v3string[128];

#define V3_BYTES(l) (uint8_t)((uint32_t)(l) >> 24), (uint8_t)((uint32_t)(l) >> 16), (uint8_t)((uint32_t)(l) >> 8), (uint8_t)(l)
#define V3_ID(name, a, b, c, d) static const v3id name = { V3_BYTES(a), V3_BYTES(b), V3_BYTES(c), V3_BYTES(d) }

V3_ID(V3_UNKNOWN,          0x00000000, 0x00000000, 0xC0000000, 0x00000046);
V3_ID(V3_STREAM,           0xC3BF6EA2, 0x30994752, 0x9B6BF990, 0x1EE33E9B);
V3_ID(V3_FACTORY2,         0x0007B650, 0xF24B4C0B, 0xA464EDB9, 0xF00B2ABB);
V3_ID(V3_FACTORY3,         0x4555A2AB, 0xC1234E57, 0x9B122910, 0x36878931);
V3_ID(V3_PLUG_FRAME,       0x367FAF01, 0xAFA94693, 0x8D4DA2A0, 0xED0882A3);
V3_ID(V3_COMPONENT,        0xE831FF31, 0xF2D54301, 0x928EBBEE, 0x25697802);
V3_ID(V3_PROCESSOR,        0x42043F99, 0xB7DA453C, 0xA569E79D, 0x9AAEC33D);
V3_ID(V3_CONTROLLER,       0xDCD7BBE3, 0x7742448D, 0xA874AACC, 0x979C759E);
V3_ID(V3_CONNECTION,       0x70A4156F, 0x6E6E4026, 0x989148BF, 0xAA60D8D1);
V3_ID(V3_MESSAGE,          0x936F033B, 0xC6C047DB, 0xBB0882F8, 0x13C1E613);
V3_ID(V3_ATTRIBUTES,       0x1E5F0AEB, 0xCC7F4533, 0xA2544011, 0x38AD5EE4);
V3_ID(V3_HOST,             0x58E595CC, 0xDB2D4969, 0x8B6AAF8C, 0x36A664E5);
V3_ID(V3_HANDLER,          0x93A0BEA3, 0x0BD045DB, 0x8E890B0C, 0xC1E46AC6);
V3_ID(V3_CHANGES,          0xA4779663, 0x0BB64A56, 0xB44384A8, 0x466FEB9D);
V3_ID(V3_QUEUE,            0x01263A18, 0xED074F6F, 0x98C9D356, 0x4686F9BA);
V3_ID(V3_EVENTS,           0x3A2C4214, 0x346349FE, 0xB2C4F397, 0xB9695A44);

// ---------------------------------------------------------------------------
// Structures. L'alignement naturel du C est celui du kit sur Mac 64 bits.
// ---------------------------------------------------------------------------
typedef struct { v3id cid; int32_t cardinality; char category[32], name[64]; } v3classinfo;
typedef struct { v3id cid; int32_t cardinality; char category[32], name[64]; uint32_t flags;
                 char subCategories[128], vendor[64], version[64], sdkVersion[64]; } v3classinfo2;

typedef struct { int32_t media, direction, channels; v3string name; int32_t type; uint32_t flags; } v3bus;
typedef struct { int32_t mode, sampleSize, maxFrames; double rate; } v3setup;
typedef struct { int32_t channels; uint64_t silence; float **buffers; } v3buffers;
typedef struct { int32_t left, top, right, bottom; } v3rect;

typedef struct {
    uint32_t state;
    double   rate;
    int64_t  position, systemTime, continuous;
    double   quarters, bar, cycleStart, cycleEnd, tempo;
    int32_t  numerator, denominator;
    struct { uint8_t key, root; int16_t mask; } chord;
    int32_t  smpte;
    struct { uint32_t fps, flags; } frameRate;
    int32_t  nextClock;
} v3context;

enum { V3_PLAYING = 1 << 1, V3_HAS_QUARTERS = 1 << 9, V3_HAS_TEMPO = 1 << 10, V3_HAS_BAR = 1 << 11,
       V3_HAS_SIGNATURE = 1 << 13, V3_HAS_CONTINUOUS = 1 << 17 };
enum { V3_REALTIME = 0, V3_OFFLINE = 2 };
enum { V3_AUDIO = 0, V3_INPUT = 0, V3_OUTPUT = 1 };
enum { V3_RELOAD = 1 << 0, V3_IO_CHANGED = 1 << 1, V3_LATENCY_CHANGED = 1 << 3 };
#define V3_STEREO 3ULL // gauche et droite

// ---------------------------------------------------------------------------
// Interfaces : un objet commence par l'adresse de sa table de fonctions
// ---------------------------------------------------------------------------
#define V3_BASE \
    v3result (*queryInterface)(void *me, const v3id iid, void **object); \
    uint32_t (*addRef)(void *me); \
    uint32_t (*release)(void *me);
#define V3_OBJECT(name) typedef struct name { const name##_table *t; } name

typedef struct { V3_BASE } v3unknown_table; V3_OBJECT(v3unknown);

typedef struct { V3_BASE
    v3result (*read)(void *me, void *data, int32_t bytes, int32_t *done);
    v3result (*write)(void *me, void *data, int32_t bytes, int32_t *done);
    v3result (*seek)(void *me, int64_t position, int32_t mode, int64_t *result);
    v3result (*tell)(void *me, int64_t *position);
} v3stream_table; V3_OBJECT(v3stream);

typedef struct { V3_BASE
    v3result (*getFactoryInfo)(void *me, void *info);
    int32_t  (*countClasses)(void *me);
    v3result (*getClassInfo)(void *me, int32_t index, v3classinfo *info);
    v3result (*createInstance)(void *me, const void *cid, const void *iid, void **object);
    v3result (*getClassInfo2)(void *me, int32_t index, v3classinfo2 *info);          // fabrique 2 et plus
    v3result (*getClassInfoUnicode)(void *me, int32_t index, void *info);            // fabrique 3
    v3result (*setHostContext)(void *me, v3unknown *context);                        // fabrique 3
} v3factory_table; V3_OBJECT(v3factory);

typedef struct { V3_BASE
    v3result (*initialize)(void *me, v3unknown *context);
    v3result (*terminate)(void *me);
    v3result (*getControllerClassId)(void *me, v3id cid);
    v3result (*setIoMode)(void *me, int32_t mode);
    int32_t  (*getBusCount)(void *me, int32_t media, int32_t direction);
    v3result (*getBusInfo)(void *me, int32_t media, int32_t direction, int32_t index, v3bus *bus);
    v3result (*getRoutingInfo)(void *me, void *in, void *out);
    v3result (*activateBus)(void *me, int32_t media, int32_t direction, int32_t index, uint8_t state);
    v3result (*setActive)(void *me, uint8_t state);
    v3result (*setState)(void *me, v3stream *state);
    v3result (*getState)(void *me, v3stream *state);
} v3component_table; V3_OBJECT(v3component);

// Une valeur qui change, et la liste de celles qui changent pendant un bloc
typedef struct { V3_BASE
    uint32_t (*getParameterId)(void *me);
    int32_t  (*getPointCount)(void *me);
    v3result (*getPoint)(void *me, int32_t index, int32_t *offset, double *value);
    v3result (*addPoint)(void *me, int32_t offset, double value, int32_t *index);
} v3queue_table; V3_OBJECT(v3queue);

typedef struct { V3_BASE
    int32_t  (*getParameterCount)(void *me);
    v3queue *(*getParameterData)(void *me, int32_t index);
    v3queue *(*addParameterData)(void *me, const uint32_t *id, int32_t *index);
} v3changes_table; V3_OBJECT(v3changes);

typedef struct { V3_BASE
    int32_t  (*getEventCount)(void *me);
    v3result (*getEvent)(void *me, int32_t index, void *event);
    v3result (*addEvent)(void *me, void *event);
} v3events_table; V3_OBJECT(v3events);

typedef struct {
    int32_t    mode, sampleSize, frames, inputCount, outputCount;
    v3buffers *inputs, *outputs;
    v3changes *inputChanges, *outputChanges;
    v3events  *inputEvents, *outputEvents;
    v3context *context;
} v3process;

typedef struct { V3_BASE
    v3result (*setBusArrangements)(void *me, uint64_t *inputs, int32_t inputCount, uint64_t *outputs, int32_t outputCount);
    v3result (*getBusArrangement)(void *me, int32_t direction, int32_t index, uint64_t *arrangement);
    v3result (*canProcessSampleSize)(void *me, int32_t size);
    uint32_t (*getLatencySamples)(void *me);
    v3result (*setupProcessing)(void *me, v3setup *setup);
    v3result (*setProcessing)(void *me, uint8_t state);
    v3result (*process)(void *me, v3process *data);
    uint32_t (*getTailSamples)(void *me);
} v3processor_table; V3_OBJECT(v3processor);

typedef struct { V3_BASE
    v3result (*resizeView)(void *me, void *view, v3rect *size);
} v3frame_table; V3_OBJECT(v3frame);

typedef struct { V3_BASE
    v3result (*isPlatformTypeSupported)(void *me, const char *type);
    v3result (*attached)(void *me, void *parent, const char *type);
    v3result (*removed)(void *me);
    v3result (*onWheel)(void *me, float distance);
    v3result (*onKeyDown)(void *me, v3char key, int16_t code, int16_t modifiers);
    v3result (*onKeyUp)(void *me, v3char key, int16_t code, int16_t modifiers);
    v3result (*getSize)(void *me, v3rect *size);
    v3result (*onSize)(void *me, v3rect *size);
    v3result (*onFocus)(void *me, uint8_t state);
    v3result (*setFrame)(void *me, v3frame *frame);
    v3result (*canResize)(void *me);
    v3result (*checkSizeConstraint)(void *me, v3rect *size);
} v3view_table; V3_OBJECT(v3view);

typedef struct { V3_BASE
    v3result (*beginEdit)(void *me, uint32_t id);
    v3result (*performEdit)(void *me, uint32_t id, double value);
    v3result (*endEdit)(void *me, uint32_t id);
    v3result (*restartComponent)(void *me, int32_t flags);
} v3handler_table; V3_OBJECT(v3handler);

typedef struct { V3_BASE
    v3result (*initialize)(void *me, v3unknown *context);
    v3result (*terminate)(void *me);
    v3result (*setComponentState)(void *me, v3stream *state);
    v3result (*setState)(void *me, v3stream *state);
    v3result (*getState)(void *me, v3stream *state);
    int32_t  (*getParameterCount)(void *me);
    v3result (*getParameterInfo)(void *me, int32_t index, void *info);
    v3result (*getParamStringByValue)(void *me, uint32_t id, double value, v3string text);
    v3result (*getParamValueByString)(void *me, uint32_t id, v3char *text, double *value);
    double   (*normalizedParamToPlain)(void *me, uint32_t id, double value);
    double   (*plainParamToNormalized)(void *me, uint32_t id, double value);
    double   (*getParamNormalized)(void *me, uint32_t id);
    v3result (*setParamNormalized)(void *me, uint32_t id, double value);
    v3result (*setComponentHandler)(void *me, v3handler *handler);
    v3view  *(*createView)(void *me, const char *name);
} v3controller_table; V3_OBJECT(v3controller);

typedef struct { V3_BASE
    v3result (*connect)(void *me, void *other);
    v3result (*disconnect)(void *me, void *other);
    v3result (*notify)(void *me, void *message);
} v3connection_table; V3_OBJECT(v3connection);

typedef struct { V3_BASE
    v3result (*setInt)(void *me, const char *id, int64_t value);
    v3result (*getInt)(void *me, const char *id, int64_t *value);
    v3result (*setFloat)(void *me, const char *id, double value);
    v3result (*getFloat)(void *me, const char *id, double *value);
    v3result (*setString)(void *me, const char *id, const v3char *text);
    v3result (*getString)(void *me, const char *id, v3char *text, uint32_t bytes);
    v3result (*setBinary)(void *me, const char *id, const void *data, uint32_t bytes);
    v3result (*getBinary)(void *me, const char *id, const void **data, uint32_t *bytes);
} v3attributes_table; V3_OBJECT(v3attributes);

typedef struct { V3_BASE
    const char   *(*getMessageID)(void *me);
    void          (*setMessageID)(void *me, const char *id);
    v3attributes *(*getAttributes)(void *me);
} v3message_table; V3_OBJECT(v3message);

typedef struct { V3_BASE
    v3result (*getName)(void *me, v3string name);
    v3result (*createInstance)(void *me, const v3id cid, const v3id iid, void **object);
} v3host_table; V3_OBJECT(v3host);

#endif
