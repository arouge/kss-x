#import "waveDrag.h"
#import "darkAlert.h"
#import <AudioToolbox/AudioToolbox.h>
#import <AudioUnit/AudioUnit.h>
#include <math.h>
#include <stdio.h>
#include <unistd.h>

NSString * const waveDragProgressed = @"waveDragProgressed";

// Au départ : le volume et le fondu, rien d'autre. Des voix sèches et centrées, prêtes à remixer.
static NSString * const kVoiceKeys[VoiceOptionCount] = { @"voicesVolume", @"voicesPan", @"voicesEQ", @"voicesReverb", @"voicesFade" };
static const BOOL kVoiceDefaults[VoiceOptionCount] = { YES, NO, NO, NO, YES };

// ---------------------------------------------------------------------------
// Mêmes bus que libKss.m et CAOutputUnit.m :
// 41 en mono (PSG, SCC, OPLL, OPL, DAC), puis les 42 voies de la MoonSound en stéréo
// ---------------------------------------------------------------------------
#define DRAG_MONO     41
#define DRAG_MOON     42
#define DRAG_BUSES    (DRAG_MONO + DRAG_MOON)
#define DRAG_CHANNELS (DRAG_MONO + DRAG_MOON * 2)
#define DRAG_BANDS    31
#define DRAG_CHUNK    4096
#define DRAG_RATE     44100

extern float opl4_balance[DRAG_MOON];   // libKss.m
extern BOOL  bus_silenced[DRAG_BUSES];  // libKss.m : ce que les solos font taire

// Tout ce qui façonne le son
typedef struct {
    float  volume[DRAG_BUSES];
    float  pan[DRAG_MONO];
    float  balance[DRAG_MOON];
    float  band[DRAG_BANDS];
    UInt32 bypass;              // 1 : égaliseur contourné
    float  wet, randomize;      // réverbération
    int    psg, scc, opll, opl; // masques : bit à 1 = voie muette
    uint32_t moonFm, moonWave;
    int    vdp, cpu;            // vitesses, 0 : automatique
    BOOL   silenced[DRAG_BUSES]; // ce que les solos font taire
} DragSettings;

// ---------------------------------------------------------------------------
// Relevé des réglages, dans le moteur qui joue
// ---------------------------------------------------------------------------
@interface CAOutputUnit (WaveDrag)
- (void)dragRead:(DragSettings *)settings;
@end

@implementation CAOutputUnit (WaveDrag)

- (void)dragRead:(DragSettings *)settings
{
    for (UInt32 bus = 0; bus < DRAG_BUSES; bus++)
    {
        AudioUnitGetParameter(m_MixerUnit, kMultiChannelMixerParam_Volume, kAudioUnitScope_Input, bus, &settings->volume[bus]);
        if (bus < DRAG_MONO)
            AudioUnitGetParameter(m_MixerUnit, kMultiChannelMixerParam_Pan, kAudioUnitScope_Input, bus, &settings->pan[bus]);
    }
    for (int band = 0; band < DRAG_BANDS; band++)
        AudioUnitGetParameter(m_EQUnit, (AudioUnitParameterID)band, kAudioUnitScope_Global, 0, &settings->band[band]);
    
    UInt32 size = sizeof(settings->bypass);
    AudioUnitGetProperty(m_EQUnit, kAudioUnitProperty_BypassEffect, kAudioUnitScope_Global, 0, &settings->bypass, &size);
    AudioUnitGetParameter(m_ReverbUnit, kReverb2Param_DryWetMix, kAudioUnitScope_Global, 0, &settings->wet);
    AudioUnitGetParameter(m_ReverbUnit, kReverb2Param_RandomizeReflections, kAudioUnitScope_Global, 0, &settings->randomize);
}

@end

@interface kssObject (WaveDrag)
- (void)dragRead:(DragSettings *)settings;
@end

@implementation kssObject (WaveDrag)

- (void)dragRead:(DragSettings *)settings
{
    memset(settings, 0, sizeof(*settings));
    [m_OutputUnit dragRead:settings];
    
    for (int bus = 0; bus < DRAG_BUSES; bus++) if (bus_silenced[bus])
    {
        settings->volume[bus] = 0.0f;
        settings->silenced[bus] = YES;
    }
    memcpy(settings->balance, opl4_balance, sizeof(settings->balance));
    
    settings->psg      = (int)m_psgMask;
    settings->scc      = (int)m_sccMask;
    settings->opll     = (int)m_opllMask;
    settings->opl      = (int)m_oplMask;
    settings->moonFm   = (uint32_t)m_opl4FmMask;
    settings->moonWave = (uint32_t)m_opl4WaveMask;
    settings->vdp      = (int)m_vdpSpeed;
    settings->cpu      = (int)m_cpuSpeed;
}

@end

// ---------------------------------------------------------------------------
// La même chaîne que CAOutputUnit.m, mais sans carte son : mixeur -> égaliseur -> réverbération
// ---------------------------------------------------------------------------
typedef struct {
    AudioUnit mixer, eq, reverb;
    const DragSettings *settings;
    float (*sound)[DRAG_CHUNK]; // un canal après l'autre
} DragGraph;

static BOOL succeeded(OSStatus error, const char *operation)
{
    if (error == noErr) return YES;
    NSLog(@"WAV : %s (%d)", operation, (int)error);
    return NO;
}

static OSStatus feedMixer(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                          UInt32 bus, UInt32 frames, AudioBufferList *data)
{
    DragGraph *graph = (DragGraph *)context;
    if (frames > DRAG_CHUNK) return kAudioUnitErr_TooManyFramesToProcess;
    if (bus < DRAG_MONO)
    {
        memcpy(data->mBuffers[0].mData, graph->sound[bus], frames * sizeof(float));
        return noErr;
    }
    
    // MoonSound : vers la droite on baisse la gauche, et inversement
    int voice = (int)bus - DRAG_MONO;
    float balance = graph->settings->balance[voice];
    for (UInt32 side = 0; side < 2 && side < data->mNumberBuffers; side++)
    {
        float cut = side ? -balance : balance, gain = cut > 0.0f ? 1.0f - cut : 1.0f;
        const float *in = graph->sound[DRAG_MONO + voice * 2 + side];
        float *out = (float *)data->mBuffers[side].mData;
        for (UInt32 i = 0; i < frames; i++) out[i] = in[i] * gain;
    }
    return noErr;
}

static OSStatus feedEq(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                       UInt32 bus, UInt32 frames, AudioBufferList *data)
{
    return AudioUnitRender(((DragGraph *)context)->mixer, flags, time, 0, frames, data);
}

static OSStatus feedReverb(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                           UInt32 bus, UInt32 frames, AudioBufferList *data)
{
    return AudioUnitRender(((DragGraph *)context)->eq, flags, time, 0, frames, data);
}

static BOOL newUnit(AudioUnit *unit, OSType type, OSType subType)
{
    AudioComponentDescription description = { type, subType, kAudioUnitManufacturer_Apple, 0, 0 };
    return succeeded(AudioComponentInstanceNew(AudioComponentFindNext(NULL, &description), unit), "création d'une unité audio");
}

static BOOL setFormat(AudioUnit unit, AudioUnitScope scope, UInt32 bus, UInt32 channels)
{
    AudioStreamBasicDescription format;
    memset(&format, 0, sizeof(format));
    format.mSampleRate       = DRAG_RATE;
    format.mFormatID         = kAudioFormatLinearPCM;
    format.mFormatFlags      = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved;
    format.mChannelsPerFrame = channels;
    format.mBitsPerChannel   = 32;
    format.mBytesPerFrame    = sizeof(Float32);
    format.mFramesPerPacket  = 1;
    format.mBytesPerPacket   = sizeof(Float32);
    return succeeded(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, scope, bus, &format, sizeof(format)), "format");
}

static BOOL setInput(AudioUnit unit, UInt32 bus, AURenderCallback function, void *context)
{
    AURenderCallbackStruct input = { function, context };
    return succeeded(AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, bus,
                                          &input, sizeof(input)), "entrée");
}

static BOOL openGraph(DragGraph *graph)
{
    if (!newUnit(&graph->mixer,  kAudioUnitType_Mixer,  kAudioUnitSubType_MultiChannelMixer) ||
        !newUnit(&graph->eq,     kAudioUnitType_Effect, kAudioUnitSubType_GraphicEQ) ||
        !newUnit(&graph->reverb, kAudioUnitType_Effect, kAudioUnitSubType_Reverb2)) return NO;
    
    UInt32 buses = DRAG_BUSES, frames = DRAG_CHUNK;
    if (!succeeded(AudioUnitSetProperty(graph->mixer, kAudioUnitProperty_ElementCount, kAudioUnitScope_Input, 0,
                                        &buses, sizeof(buses)), "nombre de bus")) return NO;
    for (UInt32 bus = 0; bus < buses; bus++)
        if (!setFormat(graph->mixer, kAudioUnitScope_Input, bus, bus < DRAG_MONO ? 1 : 2) ||
            !setInput(graph->mixer, bus, feedMixer, graph)) return NO;
    
    if (!setFormat(graph->mixer,  kAudioUnitScope_Output, 0, 2) ||
        !setFormat(graph->eq,     kAudioUnitScope_Input,  0, 2) || !setFormat(graph->eq,     kAudioUnitScope_Output, 0, 2) ||
        !setFormat(graph->reverb, kAudioUnitScope_Input,  0, 2) || !setFormat(graph->reverb, kAudioUnitScope_Output, 0, 2) ||
        !setInput(graph->eq, 0, feedEq, graph) || !setInput(graph->reverb, 0, feedReverb, graph)) return NO;
    
    AudioUnit units[3] = { graph->mixer, graph->eq, graph->reverb };
    for (int i = 0; i < 3; i++)
        if (!succeeded(AudioUnitSetProperty(units[i], kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
                                            &frames, sizeof(frames)), "taille des tranches") ||
            !succeeded(AudioUnitInitialize(units[i]), "initialisation")) return NO;
    
    // La sortie d'abord, comme CAOutputUnit.m, puis chaque bus
    const DragSettings *s = graph->settings;
    AudioUnitSetParameter(graph->mixer, kMultiChannelMixerParam_Volume, kAudioUnitScope_Output, 0, 1.0f, 0);
    for (UInt32 bus = 0; bus < buses; bus++)
    {
        AudioUnitSetParameter(graph->mixer, kMultiChannelMixerParam_Volume, kAudioUnitScope_Input, bus, s->volume[bus], 0);
        if (bus < DRAG_MONO)
            AudioUnitSetParameter(graph->mixer, kMultiChannelMixerParam_Pan, kAudioUnitScope_Input, bus, s->pan[bus], 0);
    }
    for (int band = 0; band < DRAG_BANDS; band++)
        AudioUnitSetParameter(graph->eq, (AudioUnitParameterID)band, kAudioUnitScope_Global, 0, s->band[band], 0);
    AudioUnitSetProperty(graph->eq, kAudioUnitProperty_BypassEffect, kAudioUnitScope_Global, 0, &s->bypass, sizeof(s->bypass));
    AudioUnitSetParameter(graph->reverb, kReverb2Param_RandomizeReflections, kAudioUnitScope_Global, 0, s->randomize, 0);
    AudioUnitSetParameter(graph->reverb, kReverb2Param_DryWetMix, kAudioUnitScope_Global, 0, s->wet, 0);
    return YES;
}

static void closeGraph(DragGraph *graph)
{
    AudioUnit units[3] = { graph->reverb, graph->eq, graph->mixer };
    for (int i = 0; i < 3; i++)
    {
        if (units[i] == NULL) continue;
        AudioUnitUninitialize(units[i]);
        AudioComponentInstanceDispose(units[i]);
    }
}

// ---------------------------------------------------------------------------
// Le moteur MSX, réglé et rangé dans les canaux comme dans libKss.m
// ---------------------------------------------------------------------------
static KSSPLAY *openEngine(KSS *kss, int song, const DragSettings *s)
{
    KSSPLAY *play = KSSPLAY_new(DRAG_RATE, 2, 16);
    if (play == NULL) return NULL;
    KSSPLAY_set_device_quality(play, EDSC_PSG,  1);
    KSSPLAY_set_device_quality(play, EDSC_SCC,  1);
    KSSPLAY_set_device_quality(play, EDSC_OPL,  1);
    KSSPLAY_set_device_quality(play, EDSC_OPLL, 1);
    
    // MoonSound : la même ROM d'ondes, facultative, que pour la lecture
    NSString *rom = [[NSBundle mainBundle] pathForResource:@"yrw801" ofType:@"rom"];
    if (rom == nil)
    {
        NSString *support = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject];
        rom = [support stringByAppendingPathComponent:@"KSS-X/yrw801.rom"];
    }
    KSSPLAY_load_opl4_rom(play, [rom fileSystemRepresentation]);
    
    play->opll_stereo = 0;
    KSSPLAY_set_data(play, kss);
    play->vsync_freq = s->vdp ? s->vdp : kss->pal_mode ? 50 : 60;
    KSSPLAY_reset(play, song, s->cpu);
    
    KSSPLAY_set_channel_mask(play, EDSC_PSG,  s->psg);
    KSSPLAY_set_channel_mask(play, EDSC_SCC,  s->scc);
    KSSPLAY_set_channel_mask(play, EDSC_OPL,  s->opl);
    KSSPLAY_set_channel_mask(play, EDSC_OPLL, s->opll);
    KSSPLAY_set_channel_mask(play, EDSC_OPL4_FM,   s->moonFm);
    KSSPLAY_set_channel_mask(play, EDSC_OPL4_WAVE, s->moonWave);
    return play;
}

static void playChunk(KSSPLAY *play, float (*sound)[DRAG_CHUNK], int frames)
{
    const float scale = 1.0f / 32768.0f;
    BOOL moon = NO;
    for (int n = 0; n < frames; n++)
    {
        KSSPLAY_PER_CH_OUT raw;
        KSSPLAY_calc_per_ch(play, &raw, 1);
        for (int i = 0; i < 3; i++)  sound[i][n] = ((float)raw.psg[i] + (float)raw.sng[i]) * scale;
        sound[3][n] = (float)raw.sng[3] * scale;
        for (int i = 0; i < 5; i++)  sound[4 + i][n]  = (float)raw.scc[i]  * scale;
        for (int i = 0; i < 15; i++) sound[9 + i][n]  = (float)raw.opll[i] * scale;
        for (int i = 0; i < 15; i++) sound[24 + i][n] = (float)raw.opl[i]  * scale;
        for (int i = 0; i < 2; i++)  sound[39 + i][n] = (float)raw.dac[i]  * scale;
        
        float voices[DRAG_MOON * 2];
        if (!KSSPLAY_get_opl4_voices(play, voices)) continue;
        if (!moon) memset(sound[DRAG_MONO], 0, sizeof(sound[0]) * DRAG_MOON * 2); // première note : silence avant elle
        moon = YES;
        for (int i = 0; i < DRAG_MOON * 2; i++) sound[DRAG_MONO + i][n] = voices[i] * scale;
    }
    if (!moon) memset(sound[DRAG_MONO], 0, sizeof(sound[0]) * DRAG_MOON * 2);
}

// ---------------------------------------------------------------------------
// Le fichier WAV : 16 bits, stéréo
// ---------------------------------------------------------------------------
static void put(unsigned char *at, uint32_t value, int bytes)
{
    for (int i = 0; i < bytes; i++) at[i] = (unsigned char)(value >> (8 * i));
}

static BOOL writeHeader(FILE *file, uint32_t frames, uint32_t channels)
{
    uint32_t frameSize = channels * 2;
    unsigned char h[44];
    memcpy(h, "RIFF", 4);
    put(h + 4, 36 + frames * frameSize, 4);
    memcpy(h + 8, "WAVEfmt ", 8);
    put(h + 16, 16, 4);
    put(h + 20, 1, 2);              // PCM
    put(h + 22, channels, 2);
    put(h + 24, DRAG_RATE, 4);
    put(h + 28, DRAG_RATE * frameSize, 4); // octets par seconde
    put(h + 32, frameSize, 2);
    put(h + 34, 16, 2);
    memcpy(h + 36, "data", 4);
    put(h + 40, frames * frameSize, 4);
    return fwrite(h, 1, sizeof(h), file) == sizeof(h);
}

// Le son calculé en virgule flottante devient un WAV. S'il dépasse le maximum, tout est baissé
// d'autant : le mélange reste le même, sans saturer.
static BOOL convertSound(FILE *sound, FILE *file, uint32_t frames, float peak)
{
    float in[2048];
    unsigned char out[4096];
    float gain = 32767.0f / (peak > 1.0f ? peak : 1.0f);
    
    if (fflush(sound) != 0 || fseek(sound, 0, SEEK_SET) != 0 || !writeHeader(file, frames, 2)) return NO;
    for (uint32_t done = 0; done < frames; )
    {
        uint32_t count = MIN(frames - done, 1024u);
        if (fread(in, 2 * sizeof(float), count, sound) != count) return NO;
        for (uint32_t i = 0; i < count * 2; i++) put(out + i * 2, (uint32_t)(int32_t)lrintf(in[i] * gain), 2);
        if (fwrite(out, 4, count, file) != count) return NO;
        done += count;
    }
    return YES;
}

// ---------------------------------------------------------------------------
// Un morceau à exporter, avec les réglages du moment où on l'a pris
// ---------------------------------------------------------------------------
@interface waveDragJob : NSObject
{
@public
    NSDictionary *track;
    NSString     *name;     // sans extension
    BOOL          voices;   // un dossier, avec un WAV par voix
    BOOL          keeps[VoiceOptionCount]; // ce que ces voix gardent des réglages
    int           seconds, fade; // le fondu vient après la durée
    double        progress; // fil principal seulement
    NSTimeInterval taken;   // l'instant où on l'a pris
    DragSettings  settings;
}
- (NSString *)writeToFile:(NSString *)path; // nil si tout va bien, sinon ce qui a échoué
@end

static NSMutableArray *running;  // exports en cours, fil principal seulement

@implementation waveDragJob

- (void)dealloc
{
    [track release];
    [name release];
    [super dealloc];
}

- (void)report:(double)value // moins de 0 : terminé
{
    dispatch_async(dispatch_get_main_queue(), ^{
        progress = value;
        if (value < 0) [running removeObjectIdenticalTo:self];
        else if ([running indexOfObjectIdenticalTo:self] == NSNotFound) [running addObject:self];
        [[NSNotificationCenter defaultCenter] postNotificationName:waveDragProgressed object:nil];
    });
}

- (NSString *)renderTo:(FILE *)sound engine:(KSSPLAY *)play peak:(float *)peak
{
    NSString *problem = nil;
    uint32_t total = (uint32_t)(seconds + fade) * DRAG_RATE, done = 0;
    int shown = 0;
    
    DragGraph graph;
    memset(&graph, 0, sizeof(graph));
    graph.settings = &settings;
    graph.sound = calloc(DRAG_CHANNELS, sizeof(*graph.sound));
    float *mix = malloc(DRAG_CHUNK * 4 * sizeof(float)); // gauche, droite, puis les deux entrelacées
    if (!graph.sound || !mix || !openGraph(&graph)) problem = @"The audio engine could not start.";
    
    while (done < total && !problem)
    {
        UInt32 frames = MIN(total - done, (uint32_t)DRAG_CHUNK);
        playChunk(play, graph.sound, (int)frames);
        
        // Le fondu avant l'égaliseur et la réverbération, comme dans libKss.m
        if (kssFadeGain((long long)done + frames, seconds, fade) < 1.0f)
            for (UInt32 n = 0; n < frames; n++)
            {
                float gain = kssFadeGain((long long)done + n, seconds, fade);
                for (int i = 0; i < DRAG_CHANNELS; i++) graph.sound[i][n] *= gain;
            }
        
        // AudioBufferList n'a de place que pour un tampon ; il en faut deux
        char room[sizeof(AudioBufferList) + sizeof(AudioBuffer)] __attribute__((aligned(16)));
        AudioBufferList *buffers = (AudioBufferList *)room;
        AudioBuffer *side = buffers->mBuffers;
        buffers->mNumberBuffers = 2;
        for (int i = 0; i < 2; i++)
        {
            side[i].mNumberChannels = 1;
            side[i].mDataByteSize = frames * sizeof(float);
            side[i].mData = mix + i * DRAG_CHUNK;
        }
        AudioTimeStamp time;
        memset(&time, 0, sizeof(time));
        time.mFlags = kAudioTimeStampSampleTimeValid;
        time.mSampleTime = done;
        AudioUnitRenderActionFlags flags = 0;
        if (!succeeded(AudioUnitRender(graph.reverb, &flags, &time, 0, frames, buffers), "calcul"))
        {
            problem = @"The audio engine stopped.";
            break;
        }
        
        const float *left = side[0].mData, *right = side[1].mData;
        float *both = mix + DRAG_CHUNK * 2;
        for (UInt32 i = 0; i < frames; i++)
        {
            both[i * 2] = left[i];
            both[i * 2 + 1] = right[i];
            *peak = fmaxf(*peak, fmaxf(fabsf(left[i]), fabsf(right[i])));
        }
        if (fwrite(both, 2 * sizeof(float), frames, sound) != frames) problem = @"There is not enough free space on the disk.";
        
        done += frames;
        int percent = (int)((double)done / total * 100);
        if (percent != shown) [self report:(shown = percent) / 100.0];
    }
    
    closeGraph(&graph);
    free(graph.sound);
    free(mix);
    return problem;
}

// ---------------------------------------------------------------------------
// Un WAV par voix. Les Preferences disent ce qu'elles gardent : volume, panoramique, égaliseur, réverbération, fondu.
// Sans panoramique ni réverbération, les voix sont en mono (la MoonSound garde la stéréo de la musique).
// Avec tout, elles redonnent le mélange complet une fois empilées dans un séquenceur.
// ---------------------------------------------------------------------------

// Les noms de la table de mixage
static NSString *nameOfBus(int bus, BOOL sng)
{
    static NSString * const drums[5] = { @"BD", @"HH", @"SD", @"TOM", @"CYM" };
    if (bus == 3)  return @"SNG noise";
    if (bus < 3)   return [NSString stringWithFormat:@"%@%d", sng ? @"SNG" : @"PSG", bus];
    if (bus < 9)   return [NSString stringWithFormat:@"SCC%d", bus - 4];
    if (bus < 39)
    {
        NSString *chip = bus < 24 ? @"OPLL" : @"OPL";
        int voice = (bus - 9) % 15;
        if (voice < 9)  return [NSString stringWithFormat:@"%@%d", chip, voice];
        if (voice < 14) return [NSString stringWithFormat:@"%@ %@", chip, drums[voice - 9]];
        return [chip stringByAppendingString:@" ADPCM"];
    }
    if (bus < DRAG_MONO) return [NSString stringWithFormat:@"DAC%d", bus - 39];
    int voice = bus - DRAG_MONO;
    return voice < 18 ? [NSString stringWithFormat:@"Moon FM%02d", voice] : [NSString stringWithFormat:@"Moon W%02d", voice - 18];
}

// Les périphériques, et leurs bus. On trie par périphérique, jamais voix par voix : dès qu'il joue une note,
// même à la dernière seconde, toutes ses voix ont leur fichier.
static const struct { int first, count; } kDevices[] = {
    { 0, 4 },   // PSG ou SNG
    { 4, 5 },   // SCC
    { 9, 9 },   // OPLL
    { 18, 5 },  // sa batterie
    { 24, 9 },  // OPL
    { 33, 5 },  // sa batterie
    { 38, 1 },  // son ADPCM
    { 39, 2 },  // DAC
    { 41, 18 }, // MoonSound FM
    { 59, 24 }, // MoonSound ondes
};

// Coupée dans la table de mixage : pas de fichier pour elle
static BOOL isMuted(const DragSettings *s, int bus, BOOL sng)
{
    static const int drumBits[5] = { 13, 9, 12, 11, 10 }; // BD HH SD TOM CYM
    if (bus == 3)  return !sng; // le bruit à part n'existe que sur le SNG
    if (bus < 3)   return (s->psg >> bus) & 1;
    if (bus < 9)   return (s->scc >> (bus - 4)) & 1;
    if (bus < 18)  return (s->opll >> (bus - 9)) & 1;
    if (bus < 23)  return (s->opll >> drumBits[bus - 18]) & 1;
    if (bus < 33)  return bus >= 24 && ((s->opl >> (bus - 24)) & 1);
    if (bus == 38) return (s->opl >> 14) & 1;
    if (bus < DRAG_MONO) return NO;
    int voice = bus - DRAG_MONO;
    return voice < 18 ? (s->moonFm >> voice) & 1 : (s->moonWave >> (voice - 18)) & 1;
}

// Ce que le mixeur d'Apple fait de chaque bus, à gauche et à droite : on lui envoie un signal de 1 et on regarde ce qui sort
static BOOL measureGains(DragGraph *graph, float gains[DRAG_BUSES][2])
{
    static const UInt32 frames = 1024;
    float out[2][1024];
    double sample = 0;
    memset(graph->sound, 0, sizeof(*graph->sound) * DRAG_CHANNELS);
    for (int bus = 0; bus < DRAG_BUSES; bus++)
    {
        int first = bus < DRAG_MONO ? bus : DRAG_MONO + (bus - DRAG_MONO) * 2, channels = bus < DRAG_MONO ? 1 : 2;
        for (int c = 0; c < channels; c++) for (UInt32 i = 0; i < frames; i++) graph->sound[first + c][i] = 1.0f;
        for (int pass = 0; pass < 2; pass++, sample += frames) // deux fois : le mixeur adoucit les changements
        {
            char room[sizeof(AudioBufferList) + sizeof(AudioBuffer)] __attribute__((aligned(16)));
            AudioBufferList *buffers = (AudioBufferList *)room;
            AudioBuffer *side = buffers->mBuffers;
            buffers->mNumberBuffers = 2;
            for (int i = 0; i < 2; i++)
            {
                side[i].mNumberChannels = 1;
                side[i].mDataByteSize = frames * sizeof(float);
                side[i].mData = out[i];
            }
            AudioTimeStamp time;
            memset(&time, 0, sizeof(time));
            time.mFlags = kAudioTimeStampSampleTimeValid;
            time.mSampleTime = sample;
            AudioUnitRenderActionFlags flags = 0;
            if (!succeeded(AudioUnitRender(graph->mixer, &flags, &time, 0, frames, buffers), "mesure du mixeur")) return NO;
            for (int i = 0; i < 2; i++)
            {
                float gain = ((const float *)side[i].mData)[frames - 1];
                gains[bus][i] = fabsf(gain) < 0.0001f ? 0.0f : gain;
            }
        }
        for (int c = 0; c < channels; c++) memset(graph->sound[first + c], 0, frames * sizeof(float));
    }
    return YES;
}

// Les effets d'une voix : son égaliseur et sa réverbération à elle, réglés comme ceux de la lecture
typedef struct {
    AudioUnit eq, reverb;           // NULL : sans
    float     in[2][DRAG_CHUNK];    // la voix, déjà à son volume et à sa place
} VoiceEffects;

static OSStatus feedVoice(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                          UInt32 bus, UInt32 frames, AudioBufferList *data)
{
    if (frames > DRAG_CHUNK) return kAudioUnitErr_TooManyFramesToProcess;
    for (UInt32 side = 0; side < 2 && side < data->mNumberBuffers; side++)
        memcpy(data->mBuffers[side].mData, ((VoiceEffects *)context)->in[side], frames * sizeof(float));
    return noErr;
}

static OSStatus feedVoiceReverb(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                                UInt32 bus, UInt32 frames, AudioBufferList *data)
{
    return AudioUnitRender(((VoiceEffects *)context)->eq, flags, time, 0, frames, data);
}

static BOOL openEffect(AudioUnit *unit, OSType subType, AURenderCallback input, VoiceEffects *effects)
{
    UInt32 frames = DRAG_CHUNK;
    return newUnit(unit, kAudioUnitType_Effect, subType) &&
           setFormat(*unit, kAudioUnitScope_Input, 0, 2) && setFormat(*unit, kAudioUnitScope_Output, 0, 2) &&
           setInput(*unit, 0, input, effects) &&
           succeeded(AudioUnitSetProperty(*unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
                                          &frames, sizeof(frames)), "taille des tranches") &&
           succeeded(AudioUnitInitialize(*unit), "initialisation");
}

static void closeEffects(VoiceEffects *effects)
{
    if (!effects) return;
    AudioUnit units[2] = { effects->reverb, effects->eq };
    for (int i = 0; i < 2; i++)
    {
        if (units[i] == NULL) continue;
        AudioUnitUninitialize(units[i]);
        AudioComponentInstanceDispose(units[i]);
    }
    free(effects);
}

static VoiceEffects *openEffects(const DragSettings *s, BOOL eq, BOOL reverb)
{
    VoiceEffects *effects = calloc(1, sizeof(VoiceEffects));
    if (!effects) return NULL;
    if ((eq && !openEffect(&effects->eq, kAudioUnitSubType_GraphicEQ, feedVoice, effects)) ||
        (reverb && !openEffect(&effects->reverb, kAudioUnitSubType_Reverb2, eq ? feedVoiceReverb : feedVoice, effects)))
    {
        closeEffects(effects);
        return NULL;
    }
    if (eq) for (int band = 0; band < DRAG_BANDS; band++)
        AudioUnitSetParameter(effects->eq, (AudioUnitParameterID)band, kAudioUnitScope_Global, 0, s->band[band], 0);
    if (reverb)
    {
        AudioUnitSetParameter(effects->reverb, kReverb2Param_RandomizeReflections, kAudioUnitScope_Global, 0, s->randomize, 0);
        AudioUnitSetParameter(effects->reverb, kReverb2Param_DryWetMix, kAudioUnitScope_Global, 0, s->wet, 0);
    }
    return effects;
}

// Une tranche de l'unité vers deux canaux. L'unité peut rendre ses propres tampons : on recopie.
static BOOL renderUnit(AudioUnit unit, double sample, UInt32 frames, float *left, float *right)
{
    char room[sizeof(AudioBufferList) + sizeof(AudioBuffer)] __attribute__((aligned(16)));
    AudioBufferList *buffers = (AudioBufferList *)room;
    AudioBuffer *side = buffers->mBuffers;
    float *out[2] = { left, right };
    buffers->mNumberBuffers = 2;
    for (int i = 0; i < 2; i++)
    {
        side[i].mNumberChannels = 1;
        side[i].mDataByteSize = frames * sizeof(float);
        side[i].mData = out[i];
    }
    AudioTimeStamp time;
    memset(&time, 0, sizeof(time));
    time.mFlags = kAudioTimeStampSampleTimeValid;
    time.mSampleTime = sample;
    AudioUnitRenderActionFlags flags = 0;
    if (!succeeded(AudioUnitRender(unit, &flags, &time, 0, frames, buffers), "calcul")) return NO;
    for (int i = 0; i < 2; i++) if (side[i].mData != out[i]) memcpy(out[i], side[i].mData, frames * sizeof(float));
    return YES;
}

- (NSString *)renderVoicesIn:(NSString *)folder engine:(KSSPLAY *)play sng:(BOOL)sng
{
    NSString *problem = nil;
    uint32_t total = (uint32_t)(seconds + fade) * DRAG_RATE, done = 0;
    int shown = 0, used = 0;
    FILE *files[DRAG_BUSES] = { NULL };
    int moves[DRAG_BUSES] = { 0 };      // combien de fois la voix a changé de valeur
    float heard[DRAG_BUSES][2] = { { 0 } };
    float gains[DRAG_BUSES][2];
    
    // Un égaliseur contourné ou une réverbération à zéro ne changent rien : autant s'en passer
    BOOL pan = keeps[VoicePan], eq = keeps[VoiceEQ] && !settings.bypass, reverb = keeps[VoiceReverb] && settings.wet > 0.0f;
    int fadeTime = keeps[VoiceFade] ? fade : 0; // sans fondu, la longueur reste la même et la musique continue
    VoiceEffects *effects[DRAG_BUSES] = { NULL };
    
    DragSettings levels = settings;
    if (!keeps[VoiceVolume]) for (int bus = 0; bus < DRAG_BUSES; bus++) levels.volume[bus] = settings.silenced[bus] ? 0.0f : 1.0f;
    
    DragGraph graph;
    memset(&graph, 0, sizeof(graph));
    graph.settings = &levels;
    graph.sound = calloc(DRAG_CHANNELS, sizeof(*graph.sound));
    float *voice = malloc(DRAG_CHUNK * 2 * sizeof(float)), *sideL = voice, *sideR = voice + DRAG_CHUNK;
    unsigned char *bytes = malloc(DRAG_CHUNK * 4);
    if (!graph.sound || !voice || !bytes) problem = @"The audio engine could not start.";
    else if (pan)
    {
        if (!openGraph(&graph) || !measureGains(&graph, gains)) problem = @"The audio engine could not start.";
    }
    else for (int bus = 0; bus < DRAG_BUSES; bus++) gains[bus][0] = gains[bus][1] = levels.volume[bus]; // ni panoramique ni balance
    
    while (done < total && !problem)
    {
        uint32_t frames = MIN(total - done, (uint32_t)DRAG_CHUNK);
        playChunk(play, graph.sound, (int)frames);
        for (int bus = 0; bus < DRAG_BUSES && !problem; bus++)
        {
            if (gains[bus][0] == 0.0f && gains[bus][1] == 0.0f) continue; // muette, ou volume à zéro
            BOOL mono = bus < DRAG_MONO;
            int first = mono ? bus : DRAG_MONO + (bus - DRAG_MONO) * 2, second = mono ? first : first + 1;
            uint32_t channels = mono && !pan && !reverb ? 1 : 2;
            const float *left = graph.sound[first], *right = graph.sound[second];
            
            // Son fichier est créé au premier son, même tardif ; le tri par périphérique se fait à la fin
            BOOL sounding = NO;
            for (uint32_t n = 0; n < frames; n++)
            {
                if (left[n] != 0.0f || right[n] != 0.0f) sounding = YES;
                // Compté tel que le fichier l'aura, en 16 bits : trop faible pour y laisser une trace, c'est du silence
                float l = rintf(left[n] * gains[bus][0] * 32767.0f), r = rintf(right[n] * gains[bus][1] * 32767.0f);
                if (l != heard[bus][0] || r != heard[bus][1]) moves[bus]++;
                heard[bus][0] = l;
                heard[bus][1] = r;
            }
            if (!files[bus])
            {
                if (!sounding) continue;
                NSString *path = [folder stringByAppendingPathComponent:[nameOfBus(bus, sng) stringByAppendingString:@".wav"]];
                files[bus] = fopen([path fileSystemRepresentation], "wb");
                // Le silence d'avant : tous les fichiers commencent ensemble
                if (!files[bus] || !writeHeader(files[bus], total, channels) || fseeko(files[bus], 44 + (off_t)done * channels * 2, SEEK_SET) != 0)
                {
                    problem = @"There is not enough free space on the disk.";
                    break;
                }
                if ((eq || reverb) && !(effects[bus] = openEffects(&settings, eq, reverb)))
                {
                    problem = @"The audio engine could not start.";
                    break;
                }
            }
            // Même ordre qu'à la lecture : volume, place et fondu, puis égaliseur, puis réverbération
            VoiceEffects *own = effects[bus];
            float *toL = own ? own->in[0] : sideL, *toR = own ? own->in[1] : sideR;
            for (uint32_t n = 0; n < frames; n++)
            {
                float gain = kssFadeGain((long long)done + n, seconds, fadeTime);
                toL[n] = left[n] * gains[bus][0] * gain;
                toR[n] = right[n] * gains[bus][1] * gain;
            }
            if (own && !renderUnit(reverb ? own->reverb : own->eq, done, frames, sideL, sideR))
            {
                problem = @"The audio engine stopped.";
                break;
            }
            for (uint32_t n = 0; n < frames; n++)
            {
                unsigned char *at = bytes + n * channels * 2;
                put(at, (uint32_t)(int32_t)lrintf(fmaxf(-32768.0f, fminf(32767.0f, sideL[n] * 32767.0f))), 2);
                if (channels == 2) put(at + 2, (uint32_t)(int32_t)lrintf(fmaxf(-32768.0f, fminf(32767.0f, sideR[n] * 32767.0f))), 2);
            }
            if (fwrite(bytes, channels * 2, frames, files[bus]) != frames) problem = @"There is not enough free space on the disk.";
        }
        done += frames;
        int percent = (int)((double)done / total * 100);
        if (percent != shown) [self report:(shown = percent) / 100.0];
    }
    
    // Le morceau est fini : on sait maintenant quels périphériques ont joué
    for (size_t d = 0; d < sizeof(kDevices) / sizeof(kDevices[0]); d++)
    {
        int first = kDevices[d].first, end = first + kDevices[d].count;
        BOOL played = NO;
        // Le PSG peut rester bloqué sur une valeur fixe, qui ne s'entend pas : quelques changements ne sont pas une note
        for (int bus = first; bus < end; bus++) if (moves[bus] >= 64) played = YES;
        
        for (int bus = first; bus < end; bus++)
        {
            NSString *path = [folder stringByAppendingPathComponent:[nameOfBus(bus, sng) stringByAppendingString:@".wav"]];
            if (played && !problem && !files[bus] && (gains[bus][0] != 0.0f || gains[bus][1] != 0.0f) && !isMuted(&settings, bus, sng))
            {
                // Une voix restée silencieuse d'un périphérique qui joue : un fichier de silence, de la même longueur
                uint32_t channels = bus < DRAG_MONO && !pan && !reverb ? 1 : 2;
                files[bus] = fopen([path fileSystemRepresentation], "wb");
                if (!files[bus] || !writeHeader(files[bus], total, channels) || fflush(files[bus]) != 0 ||
                    ftruncate(fileno(files[bus]), 44 + (off_t)total * channels * 2) != 0) problem = @"There is not enough free space on the disk.";
            }
            if (!files[bus]) continue;
            if (fclose(files[bus]) != 0 && !problem) problem = @"There is not enough free space on the disk.";
            files[bus] = NULL;
            if (played) used++;
            else [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
        }
    }
    for (int bus = 0; bus < DRAG_BUSES; bus++)
    {
        if (files[bus]) fclose(files[bus]);
        closeEffects(effects[bus]);
    }
    closeGraph(&graph);
    free(graph.sound);
    free(voice);
    free(bytes);
    if (!problem && used == 0) problem = @"No voice can be heard in this song. Check the mutes and solos of the mixing desk.";
    return problem;
}

// Tout se prépare dans un dossier temporaire : rien n'arrive sur le bureau avant d'être fini
- (NSString *)writeToFolder:(NSString *)path
{
    const char *source = [[track objectForKey:@"fileLocation"] UTF8String];
    KSS *kss = source ? KSS_load_file((char *)source) : NULL;
    if (kss == NULL) return @"The music file could not be read.";
    
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *problem = nil, *work = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                      [@"KSS-X-" stringByAppendingString:[[NSProcessInfo processInfo] globallyUniqueString]]];
    KSSPLAY *play = openEngine(kss, [[track objectForKey:@"trackNumber"] intValue], &settings);
    if (!play) problem = @"The audio engine could not start.";
    else if (![files createDirectoryAtPath:work withIntermediateDirectories:YES attributes:nil error:NULL])
        problem = @"There is not enough free space on the disk.";
    else problem = [self renderVoicesIn:work engine:play sng:kss->sn76489 != 0];
    if (play) KSSPLAY_delete(play);
    KSS_delete(kss);
    
    if (!problem)
    {
        [files removeItemAtPath:path error:NULL]; // au plus un dossier vide : voir freePath
        if (![files moveItemAtPath:work toPath:path error:NULL]) problem = @"KSS-X can't write in this folder, or the disk is full.";
    }
    [files removeItemAtPath:work error:NULL];
    return problem;
}

- (NSString *)writeToFile:(NSString *)path
{
    // Le chemin peut désigner un fichier dans un zip : /Musique/Jeu.zip/Jeu.kss
    const char *source = [[track objectForKey:@"fileLocation"] UTF8String];
    KSS *kss = source ? KSS_load_file((char *)source) : NULL;
    if (kss == NULL) return @"The music file could not be read.";
    
    NSString *problem = nil;
    float peak = 0.0f;
    FILE *sound = tmpfile(); // disparaît tout seul à la fermeture
    KSSPLAY *play = openEngine(kss, [[track objectForKey:@"trackNumber"] intValue], &settings);
    if (!sound)     problem = @"There is not enough free space on the disk.";
    else if (!play) problem = @"The audio engine could not start.";
    else            problem = [self renderTo:sound engine:play peak:&peak];
    if (play) KSSPLAY_delete(play);
    KSS_delete(kss);
    
    // Le fichier n'apparaît qu'une fois le son prêt : jamais de WAV à moitié calculé
    if (!problem)
    {
        FILE *file = fopen([path fileSystemRepresentation], "wb");
        if (!file) problem = @"KSS-X can't write in this folder.";
        else
        {
            BOOL ok = convertSound(sound, file, (uint32_t)(seconds + fade) * DRAG_RATE, peak);
            if (fclose(file) != 0 || !ok)
            {
                problem = @"There is not enough free space on the disk.";
                [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
            }
        }
    }
    if (sound) fclose(sound);
    return problem;
}

@end

// ---------------------------------------------------------------------------
@implementation waveDrag

static kssObject *dragEngine;
static waveDrag  *shared;

+ (void)installWithEngine:(kssObject *)engine
{
    if (shared) return;
    dragEngine = engine;
    running = [[NSMutableArray alloc] init];
    shared = [[waveDrag alloc] init];
}

- (id)init
{
    self = [super init];
    if (self)
    {
        queue = [[NSOperationQueue alloc] init];
        [queue setMaxConcurrentOperationCount:1]; // plusieurs morceaux lâchés : l'un après l'autre
        [queue setQualityOfService:NSQualityOfServiceUserInitiated];
    }
    return self;
}

+ (BOOL)keeps:(VoiceOption)option
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    return [defaults objectForKey:kVoiceKeys[option]] ? [defaults boolForKey:kVoiceKeys[option]] : kVoiceDefaults[option];
}

+ (void)setKeeps:(BOOL)keeps option:(VoiceOption)option
{
    [[NSUserDefaults standardUserDefaults] setBool:keeps forKey:kVoiceKeys[option]];
}

+ (double)progressOfTrack:(NSDictionary *)track
{
    for (waveDragJob *job in running) if (job->track == track) return job->progress;
    return -1;
}

+ (id<NSPasteboardWriting>)writerForTrack:(NSDictionary *)track name:(NSString *)name duration:(int)seconds fade:(int)fade voices:(BOOL)voices
{
    if (!shared || !track || seconds <= 0) return nil;
    
    waveDragJob *job = [[[waveDragJob alloc] init] autorelease];
    job->track = [track retain];
    job->name = [name copy];
    job->voices = voices;
    for (int i = 0; i < VoiceOptionCount; i++) job->keeps[i] = [waveDrag keeps:(VoiceOption)i];
    job->seconds = seconds;
    job->fade = MAX(0, fade);
    job->taken = [NSDate timeIntervalSinceReferenceDate];
    [dragEngine dragRead:&job->settings];
    
    // Un fichier promis : il n'est calculé que si on le lâche quelque part
    NSString *type = voices ? @"public.folder" : @"com.microsoft.waveform-audio";
    NSFilePromiseProvider *provider = [[[NSFilePromiseProvider alloc] initWithFileType:type delegate:shared] autorelease];
    [provider setUserInfo:job];
    return provider;
}

#pragma mark Promesse de fichier

- (NSOperationQueue *)operationQueueForFilePromiseProvider:(NSFilePromiseProvider *)provider
{
    return queue;
}

- (NSString *)filePromiseProvider:(NSFilePromiseProvider *)provider fileNameForType:(NSString *)fileType
{
    waveDragJob *job = [provider userInfo];
    return job->voices ? job->name : [job->name stringByAppendingString:@".wav"];
}

// Ne jamais écraser ce qui est déjà là : Titre.wav, Titre 2.wav... ou Titre, Titre 2... pour un dossier.
// Un fichier ou un dossier vide ne compte pas.
static BOOL isTaken(NSString *path)
{
    NSFileManager *files = [NSFileManager defaultManager];
    BOOL folder = NO;
    if (![files fileExistsAtPath:path isDirectory:&folder]) return NO;
    if (folder) return [[files contentsOfDirectoryAtPath:path error:NULL] count] > 0;
    return [[files attributesOfItemAtPath:path error:NULL] fileSize] > 0;
}

static NSString *freePath(NSString *path, BOOL folder)
{
    NSString *start = folder ? path : [path stringByDeletingPathExtension], *candidate = path;
    for (int i = 2; isTaken(candidate); i++) candidate = [NSString stringWithFormat:@"%@ %d%@", start, i, folder ? @"" : @".wav"];
    return candidate;
}

- (void)filePromiseProvider:(NSFilePromiseProvider *)provider writePromiseToURL:(NSURL *)url
          completionHandler:(void (^)(NSError *error))completionHandler
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    waveDragJob *job = [provider userInfo];
    
    // Le Finder est devant : sans cela, macOS pourrait ralentir KSS-X
    id activity = [[NSProcessInfo processInfo] beginActivityWithOptions:NSActivityUserInitiated reason:@"WAV export"];
    [job report:0];
    NSString *path = freePath([url path], job->voices);
    NSString *problem = job->voices ? [job writeToFolder:path] : [job writeToFile:path];
    [job report:-1];
    [[NSProcessInfo processInfo] endActivity:activity];
    
    NSError *error = nil;
    if (problem)
    {
        error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteUnknownError
                                userInfo:[NSDictionary dictionaryWithObject:problem forKey:NSLocalizedDescriptionKey]];
        dispatch_async(dispatch_get_main_queue(), ^{
            // Vingt morceaux lâchés au mauvais endroit : une seule alerte
            static NSTimeInterval alerted;
            if (job->taken < alerted) return;
            alerted = [NSDate timeIntervalSinceReferenceDate];
            [darkAlert runWithTitle:(job->voices ? @"The voices were not exported" : @"The WAV file was not created") message:problem notes:nil buttons:[NSArray arrayWithObject:@"OK"]];
        });
    }
    completionHandler(error);
    [pool release];
}

@end
