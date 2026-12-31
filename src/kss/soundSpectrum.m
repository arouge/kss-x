#import "soundSpectrum.h"
#import "vstRack.h"
#import <AudioToolbox/AudioToolbox.h>
#import <AudioUnit/AudioUnit.h>
#include <math.h>
#include <stdatomic.h>

#define SPECTRUM_SIZE 4096   // échantillons analysés : environ 11 Hz de finesse
#define SPECTRUM_RING 16384  // ceux qu'on garde ; une puissance de 2

static const float kLowest = 40.0f, kHighest = 16000.0f; // Hz
static const float kFloorDb = -76.0f, kTopDb = -24.0f;   // bas et haut de l'image, d'après de vraies musiques SCC et FM
static const float kTiltDb = 3.0f; // par octave autour de 1 kHz : sans elle, les aigus, toujours plus faibles, ne se verraient pas

// ---------------------------------------------------------------------------
// Fil audio : on ne fait que recopier le son. Ni verrou, ni allocation, ni Objective-C.
// ---------------------------------------------------------------------------
static float ring[SPECTRUM_RING];
static _Atomic uint32_t written; // nombre total d'échantillons reçus

static OSStatus recordSound(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                            UInt32 bus, UInt32 frames, AudioBufferList *data)
{
    if (!(*flags & kAudioUnitRenderAction_PostRender) || (*flags & kAudioUnitRenderAction_PostRenderError)) return noErr;
    if (bus != 0 || data == NULL || data->mNumberBuffers == 0) return noErr;
    vstRackSound(flags, frames, data); // les effets d'abord : le spectre montre ce qu'on entend
    
    // Un tampon par côté, ou les deux côtés entrelacés dans un seul
    const AudioBuffer *buffers = data->mBuffers;
    UInt32 step = buffers[0].mNumberChannels ? buffers[0].mNumberChannels : 1;
    const float *left = (const float *)buffers[0].mData, *right = left;
    if (data->mNumberBuffers > 1) right = (const float *)buffers[1].mData;
    else if (step > 1) right = left + 1;
    if (left == NULL || right == NULL) return noErr;
    
    uint32_t at = atomic_load_explicit(&written, memory_order_relaxed);
    for (UInt32 i = 0; i < frames; i++) ring[(at + i) & (SPECTRUM_RING - 1)] = (left[i * step] + right[i * step]) * 0.5f;
    atomic_store_explicit(&written, at + frames, memory_order_release);
    return noErr;
}

// ---------------------------------------------------------------------------
@interface CAOutputUnit (SoundSpectrum)
- (AudioUnit)spectrumUnit;
@end

@implementation CAOutputUnit (SoundSpectrum)
- (AudioUnit)spectrumUnit { return m_MixerUnit; } // la chaîne d'effets agit à sa sortie, juste avant le spectre
@end

@interface kssObject (SoundSpectrum)
- (AudioUnit)spectrumUnit;
@end

@implementation kssObject (SoundSpectrum)
- (AudioUnit)spectrumUnit { return [m_OutputUnit spectrumUnit]; }
@end

// ---------------------------------------------------------------------------
// Transformée de Fourier rapide, sur place
// ---------------------------------------------------------------------------
static float window[SPECTRUM_SIZE], cosines[SPECTRUM_SIZE / 2], sines[SPECTRUM_SIZE / 2];

static void prepare(void)
{
    for (int i = 0; i < SPECTRUM_SIZE; i++) window[i] = 0.5f - 0.5f * (float)cos(2 * M_PI * i / SPECTRUM_SIZE);
    for (int i = 0; i < SPECTRUM_SIZE / 2; i++)
    {
        cosines[i] = (float)cos(2 * M_PI * i / SPECTRUM_SIZE);
        sines[i] = (float)-sin(2 * M_PI * i / SPECTRUM_SIZE);
    }
}

static void transform(float *re, float *im)
{
    for (int i = 1, j = 0; i < SPECTRUM_SIZE; i++)
    {
        int bit = SPECTRUM_SIZE >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j ^= bit;
        if (i >= j) continue;
        float swap = re[i]; re[i] = re[j]; re[j] = swap;
        swap = im[i]; im[i] = im[j]; im[j] = swap;
    }
    for (int length = 2; length <= SPECTRUM_SIZE; length <<= 1)
    {
        int half = length / 2, stride = SPECTRUM_SIZE / length;
        for (int start = 0; start < SPECTRUM_SIZE; start += length)
            for (int k = 0; k < half; k++)
            {
                int a = start + k, b = a + half;
                float c = cosines[k * stride], s = sines[k * stride];
                float x = re[b] * c - im[b] * s, y = re[b] * s + im[b] * c;
                re[b] = re[a] - x; im[b] = im[a] - y;
                re[a] += x;        im[a] += y;
            }
    }
}

// ---------------------------------------------------------------------------
@implementation soundSpectrum

static AudioUnit tapped;

+ (void)installWithEngine:(kssObject *)engine
{
    if (tapped) return;
    prepare();
    AudioUnit unit = [engine spectrumUnit];
    if (unit == NULL) return;
    OSStatus error = AudioUnitAddRenderNotify(unit, recordSound, NULL);
    if (error == noErr) tapped = unit;
    else NSLog(@"Spectre : écoute impossible (%d)", (int)error);
}

static float level[SPECTRUM_SIZE / 2], perHz;

// Analyse le son arrivé depuis la dernière fois, s'il y en a. Renvoie le numéro de l'analyse, 0 : aucune encore.
static uint32_t analyse(void)
{
    static uint32_t seen, analysis;
    static float re[SPECTRUM_SIZE], im[SPECTRUM_SIZE];
    
    uint32_t end = atomic_load_explicit(&written, memory_order_acquire);
    if (!tapped || end == seen) return analysis;
    seen = end;
    for (uint32_t i = 0; i < SPECTRUM_SIZE; i++)
    {
        re[i] = ring[(end - SPECTRUM_SIZE + i) & (SPECTRUM_RING - 1)] * window[i];
        im[i] = 0.0f;
    }
    transform(re, im);
    for (int i = 0; i < SPECTRUM_SIZE / 2; i++) level[i] = sqrtf(re[i] * re[i] + im[i] * im[i]) * 4.0f / SPECTRUM_SIZE;
    
    // La fréquence change avec la sortie audio
    Float64 rate = 0;
    UInt32 size = sizeof(rate);
    if (AudioUnitGetProperty(tapped, kAudioUnitProperty_SampleRate, kAudioUnitScope_Output, 0, &rate, &size) != noErr || rate < 8000) rate = 44100;
    perHz = SPECTRUM_SIZE / (float)rate;
    return ++analysis;
}

static void fillBars(float *bars, int count, float lowest, float highest)
{
    // Chaque barre couvre le même intervalle musical, et montre son point le plus fort
    float ratio = powf(highest / lowest, 1.0f / count), from = lowest;
    for (int bar = 0; bar < count; bar++, from *= ratio)
    {
        float first = from * perHz, last = first * ratio, middle = (first + last) / 2, best = 0.0f;
        int below = (int)middle;
        if (below + 1 < SPECTRUM_SIZE / 2) best = level[below] + (level[below + 1] - level[below]) * (middle - below); // graves : entre deux points
        for (int i = (int)ceilf(first); i < last && i < SPECTRUM_SIZE / 2; i++) best = fmaxf(best, level[i]);
        
        float db = 20.0f * log10f(best + 1e-9f) + kTiltDb * log2f(from * sqrtf(ratio) / 1000.0f);
        bars[bar] = fminf(1.0f, fmaxf(0.0f, (db - kFloorDb) / (kTopDb - kFloorDb)));
    }
}

+ (BOOL)readBars:(float *)bars count:(int)count
{
    static uint32_t shown;
    uint32_t now = analyse();
    if (now == shown) return NO;
    shown = now;
    fillBars(bars, count, kLowest, kHighest);
    return YES;
}

+ (BOOL)readHeights:(float *)heights count:(int)count from:(float)lowest to:(float)highest
{
    static uint32_t shown;
    uint32_t now = analyse();
    if (now == shown) return NO;
    shown = now;
    fillBars(heights, count, lowest, highest);
    return YES;
}

@end
