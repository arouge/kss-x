#import "mixingDesk.h"
#import "patchBay.h"
#import "localized.h"
#include <math.h>

// ---------------------------------------------------------------------------
// Partagé avec libKss.m : mêmes tailles que TOTAL_CHANNELS, MAX_BUFFER et OPL4_VOICES
// ---------------------------------------------------------------------------
#define DESK_MONO     41                        // bus mono ; au-delà, un bus stéréo par voie MoonSound
#define DESK_MOON     42                        // 18 voies FM puis 24 voies d'ondes
#define DESK_CHANNELS (DESK_MONO + DESK_MOON * 2)
#define DESK_FRAMES   4096
extern float ch_out_f[2][DESK_CHANNELS][DESK_FRAMES];
extern float opl4_balance[DESK_MOON];
#define DESK_BUSES (DESK_MONO + DESK_MOON)
#define DESK_DRUMS 18                           // les cinq percussions de l'OPLL, chacune sur son bus
#define DESK_DRUM_BUSES 5
#define DESK_ALL_DRUMS (-1)                     // pour écouter : leurs cinq bus ensemble
extern BOOL bus_silenced[DESK_BUSES]; // bus que les solos font taire

// ---------------------------------------------------------------------------
// Accès au mixeur et au moteur
// ---------------------------------------------------------------------------
@interface CAOutputUnit (MixingDesk)
- (float)deskParameter:(AudioUnitParameterID)parameter bus:(UInt32)bus;
- (void)deskSetParameter:(AudioUnitParameterID)parameter bus:(UInt32)bus value:(float)value;
@end

@implementation CAOutputUnit (MixingDesk)

- (float)deskParameter:(AudioUnitParameterID)parameter bus:(UInt32)bus
{
    AudioUnitParameterValue value = 0.0f;
    if (m_MixerUnit)
        AudioUnitGetParameter(m_MixerUnit, parameter, kAudioUnitScope_Input, bus, &value);
    return value;
}

- (void)deskSetParameter:(AudioUnitParameterID)parameter bus:(UInt32)bus value:(float)value
{
    if (m_MixerUnit)
        AudioUnitSetParameter(m_MixerUnit, parameter, kAudioUnitScope_Input, bus, value, 0);
}

@end

// Ce que les registres du PSG disent d'une voie
typedef struct {
    int tone, noise;    // carré, bruit
    int period;         // du carré, 12 bits
    int volume;         // 0 à 15
    int envelope;       // 1 : le volume est piloté par l'enveloppe
    int shape, envPeriod;
    int noisePeriod;    // 0 à 31, commun aux trois voies
} DeskPsgState;

typedef struct {
    signed char wave[32]; // la forme d'onde programmée
    int period;           // 12 bits ; 0 si la voie ne joue pas
} DeskSccState;

// Une voie FM (OPLL, OPL ou MoonSound), l'ADPCM de l'OPL, ou une voie d'ondes de la MoonSound
typedef struct {
    float hz;           // note entendue, 0 si inconnue ou si la voie n'a pas encore servi
    int   instrument;   // OPLL : 0 à 15, 16 et plus pour la batterie ; -1 sur l'OPL
    int   mod, car;     // multiples de fréquence, en demis (1 = moitié, 2 = une fois...)
    float sampleRate;   // ADPCM, en Hz
    int   fourOp;       // MoonSound : 1 première voie d'un son à 4 opérateurs, 2 voie qu'il occupe
    int   sample;       // ondes : numéro de l'échantillon + 1, 0 si la voie n'a pas encore servi
    float ratio;        // ondes : vitesse de lecture, sans unité
    int   track;        // son numéro dans la baie de brassage
    int   patched;      // un câble y arrive : 1, ou -1 si elle se tait parce que ses notes sont parties ailleurs
} DeskFmState;

#define SCOPE_POINTS 48

@interface kssObject (MixingDesk)
- (CAOutputUnit *)deskOutput;
- (void)deskPsgState:(DeskPsgState *)state voice:(int)voice;
- (void)deskSccState:(DeskSccState *)state voice:(int)voice;
- (void)deskOpllState:(DeskFmState *)state voice:(int)voice;
- (void)deskOplState:(DeskFmState *)state voice:(int)voice;
- (void)deskMoonFmState:(DeskFmState *)state voice:(int)voice;
- (void)deskMoonWaveState:(DeskFmState *)state voice:(int)voice;
- (BOOL)deskScope:(signed char *)points ofBus:(int)bus hz:(float)hz;
- (float)deskMeasurePitchOfBus:(int)bus;
- (BOOL)deskMixWave:(signed char *)points count:(int)count;
- (long)deskSongKey;
- (void)deskLevels:(float *)levels ofBus:(int)bus; // gauche et droite ; identiques sur un bus mono
@end

@implementation kssObject (MixingDesk)

- (CAOutputUnit *)deskOutput
{
    return m_OutputUnit;
}

// Avec un câble de la baie de brassage, la piste joue les notes d'une autre : c'est cette note-là qu'on montre
- (BOOL)deskPatched:(int)track hz:(float *)hz
{
    int source = [patchBay sourceOfTrack:track];
    if (source == track) return NO;
    *hz = source < 0 ? 0.0f : KSSPLAY_get_note(kssplay, source, NULL);
    if (*hz > 0.0f)
    {
        // Avec les réglages OCTAVE et DÉSACCORD de la piste, comme dans kssroute.c
        ROUTES routes;
        [patchBay readRoutes:&routes];
        *hz *= exp2f(routes.sound[track].octave + routes.sound[track].cents / 1200.0f);
    }
    return YES;
}

// La même chose pour une voie FM ou d'ondes : ce que le morceau avait prévu pour elle ne la concerne plus
- (BOOL)deskPatched:(int)track state:(DeskFmState *)state
{
    memset(state, 0, sizeof(*state));
    state->instrument = -1;
    state->track = track;
    if (![self deskPatched:track hz:&state->hz]) return NO;
    state->patched = [patchBay sourceOfTrack:track] < 0 ? -1 : 1;
    return YES;
}

- (void)deskPsgState:(DeskPsgState *)state voice:(int)voice
{
    float hz;
    if ([self deskPatched:ROUTE_PSG + voice hz:&hz])
    {
        memset(state, 0, sizeof(*state));
        if ([patchBay sourceOfTrack:ROUTE_PSG + voice] < 0)
        {
            // Ses notes sont parties, son bruit est resté : voir psg_noise() dans kssplay.c
            const uint8_t *reg = kssplay->vm->psg->reg;
            if (!kssplay->kss || kssplay->kss->sn76489 || [patchBay takesNoise] || (reg[7] >> (voice + 3) & 1)) return;
            state->noise       = 1;
            state->noisePeriod = reg[6] & 31;
            state->volume      = reg[8 + voice] & 15;
            state->envelope    = reg[8 + voice] >> 4 & 1;
            if (!state->envelope) return;
            state->shape       = reg[13] & 15;
            state->envPeriod   = reg[11] | reg[12] << 8;
            return;
        }
        if (hz <= 0.0f) return;
        state->tone = 1;
        state->period = (int)lroundf(3579545.0f / 32 / hz);
        state->volume = 15;
        return;
    }
    const uint8_t *reg = kssplay->vm->psg->reg;
    state->tone        = !(reg[7] >> voice & 1);
    state->noise       = !(reg[7] >> (voice + 3) & 1) && ![patchBay takesNoise];
    state->period      = (int)lroundf((reg[voice * 2] | (reg[voice * 2 + 1] & 15) << 8) / kssplay->vm->tune[0]); // tune : 1, sauf un VGM d'une autre machine
    state->volume      = reg[8 + voice] & 15;
    state->envelope    = reg[8 + voice] >> 4 & 1;
    state->shape       = reg[13] & 15;
    state->envPeriod   = reg[11] | reg[12] << 8;
    state->noisePeriod = reg[6] & 31;

    // On oublie ce qui ne s'entend pas, pour ne redessiner que si l'image change
    if (!state->envelope) state->shape = state->envPeriod = 0;
    if (!state->noise) state->noisePeriod = 0;
    if (!state->tone) state->period = 0;
}

static int cyclesInWave(const signed char *wave);
static BOOL isFlat(const signed char *wave);

- (void)deskSccState:(DeskSccState *)state voice:(int)voice
{
    const SCC *scc = kssplay->vm->scc;
    memcpy(state->wave, scc->wave[voice], sizeof(state->wave));
    state->period = (scc->ch_enable >> voice & 1) && scc->volume[voice] ? (int)lroundf((scc->freq[voice] + 1) / kssplay->vm->tune[1]) - 1 : 0;
    float hz;
    if ([self deskPatched:ROUTE_SCC + voice hz:&hz])
    {
        // L'onde de la baie de brassage, comme playScc() dans kssroute.c
        ROUTES routes;
        [patchBay readRoutes:&routes];
        const ROUTE_SOUND *sound = &routes.sound[ROUTE_SCC + voice];
        if (sound->custom) memcpy(state->wave, sound->wave, sizeof(state->wave));
        else if (isFlat(state->wave)) ROUTE_default_wave(voice, (int8_t *)state->wave);
        state->period = hz > 0.0f ? (int)lroundf(3579545.0f / 32 / hz * cyclesInWave(state->wave)) - 1 : 0;
    }
}

static int doubledMultiple(int ml)
{
    static const unsigned char table[16] = { 1, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 20, 24, 24, 30, 30 }; // celle de la puce
    return table[ml & 15];
}

static int commonDivisor(int a, int b)
{
    while (b) { int rest = a % b; a = b; b = rest; }
    return a;
}

// Le motif FM complet revient à la plus grande fréquence commune aux deux opérateurs
static float fmPitch(float base, int mod, int car)
{
    return base * commonDivisor(mod, car) / 2.0f;
}

- (void)deskOpllState:(DeskFmState *)state voice:(int)voice
{
    const OPLL *opll = kssplay->vm->opll;
    if (voice == 9) // la batterie : pas de note à montrer
    {
        memset(state, 0, sizeof(*state));
        state->instrument = opll->rhythm_mode ? 16 : -1;
        return;
    }
    int high = opll->reg[0x20 + voice], fnum = opll->reg[0x10 + voice] | (high & 1) << 8;
    if ([self deskPatched:ROUTE_OPLL + voice state:state]) return;
    state->instrument = opll->patch_number[voice];
    state->mod = doubledMultiple(opll->slot[voice * 2].patch->ML);
    state->car = doubledMultiple(opll->slot[voice * 2 + 1].patch->ML);
    if (state->instrument <= 15)
        state->hz = kssplay->vm->tune[2] * fmPitch(fnum * (3579545.0f / 72) / (1 << (19 - (high >> 1 & 7))), state->mod, state->car);
}

- (void)deskOplState:(DeskFmState *)state voice:(int)voice
{
    const OPL *opl = kssplay->vm->opl;
    if (voice == 9)
    {
        memset(state, 0, sizeof(*state));
        state->instrument = -1;
        state->sampleRate = (opl->reg[0x10] | opl->reg[0x11] << 8) / 65536.0f * (3579545.0f / 72) * kssplay->vm->tune[3];
        return;
    }
    if ([self deskPatched:ROUTE_OPL + voice state:state]) return;
    if (voice >= 6 && opl->rhythm_mode) // la batterie prend ces trois voies
    {
        state->instrument = 16;
        return;
    }
    int high = opl->reg[0xB0 + voice], fnum = opl->reg[0xA0 + voice] | (high & 3) << 8;
    state->mod = doubledMultiple(opl->slot[voice * 2].patch->ML);
    state->car = doubledMultiple(opl->slot[voice * 2 + 1].patch->ML);
    state->hz = kssplay->vm->tune[3] * fmPitch(fnum * (3579545.0f / 72) / (1 << (20 - (high >> 2 & 7))), state->mod, state->car);
}

- (void)deskMoonFmState:(DeskFmState *)state voice:(int)voice
{
    static const unsigned char firstOperator[9] = { 0, 1, 2, 8, 9, 10, 16, 17, 18 };
    const uint8_t *all = kssplay->vm->opl4->fm_reg, *reg = all + (voice < 9 ? 0 : 0x100);
    int channel = voice % 9, op = firstOperator[channel];

    if ([self deskPatched:ROUTE_MOON + voice state:state]) return;
    if (voice >= 6 && voice < 9 && (all[0xBD] & 0x20)) // batterie FM
    {
        state->instrument = 16;
        return;
    }

    state->mod = doubledMultiple(reg[0x20 + op]);
    state->car = doubledMultiple(reg[0x23 + op]);
    int common = commonDivisor(state->mod, state->car);

    // Sons à 4 opérateurs : les voies vont par paires, 0 et 3, 1 et 4, 2 et 5 dans chaque moitié
    if (channel < 6 && (all[0x104] >> (channel % 3 + (voice < 9 ? 0 : 3)) & 1))
    {
        state->fourOp = channel < 3 ? 1 : 2;
        if (state->fourOp == 2) return;
        int next = firstOperator[channel + 3];
        common = commonDivisor(common, commonDivisor(doubledMultiple(reg[0x20 + next]), doubledMultiple(reg[0x23 + next])));
    }
    int high = reg[0xB0 + channel], fnum = reg[0xA0 + channel] | (high & 3) << 8;
    state->hz = fnum * (33868800.0f / 684) / (1 << (20 - (high >> 2 & 7))) * common / 2.0f;
}

- (void)deskMoonWaveState:(DeskFmState *)state voice:(int)voice
{
    const uint8_t *reg = kssplay->vm->opl4->wave_reg;
    int low = reg[0x20 + voice], high = reg[0x38 + voice];
    int octave = high >> 4, fnum = (high & 7) << 7 | low >> 1;
    if (octave > 7) octave -= 16;

    if ([self deskPatched:ROUTE_WAVE + voice state:state]) return;
    if (!kssplay->vm->opl4->active || (!low && !high)) return;
    state->sample = ((low & 1) << 8 | reg[0x08 + voice]) + 1;
    state->ratio = ldexpf(1.0f + fnum / 1024.0f, octave);
}

// Change avec le morceau : les échantillons ne sont alors plus les mêmes
- (long)deskSongKey
{
    return (long)[m_kssFile hash] * 31 + (long)kss * 7 + (long)m_songNumber;
}

// Copie du son d'un bus autour de la position de lecture ; les deux côtés d'un bus stéréo sont additionnés
- (BOOL)deskCopy:(float *)out length:(int)length ofBus:(int)bus
{
    int size = (int)m_bufferSize;
    if (size > DESK_FRAMES) size = DESK_FRAMES;
    if (length <= 0 || length > size || !m_OutputUnit || ![m_OutputUnit isRunning]) return NO;

    int start = position;
    if (start > size - length) start = size - length;
    if (start < 0) start = 0;

    if (bus == DESK_ALL_DRUMS)
    {
        float one[DESK_FRAMES];
        memset(out, 0, sizeof(float) * length);
        for (int b = 0; b < DESK_DRUM_BUSES; b++)
        {
            if (![self deskCopy:one length:length ofBus:DESK_DRUMS + b]) return NO;
            for (int i = 0; i < length; i++) out[i] += one[i];
        }
        return YES;
    }

    BOOL stereo = bus >= DESK_MONO;
    int buffer = whichBuffer ? 0 : 1, channel = stereo ? DESK_MONO + (bus - DESK_MONO) * 2 : bus;
    const float *left = ch_out_f[buffer][channel] + start;
    if (!stereo)
    {
        memcpy(out, left, sizeof(float) * length);
        return YES;
    }
    const float *right = ch_out_f[buffer][channel + 1] + start;
    for (int i = 0; i < length; i++) out[i] = (left[i] + right[i]) * 0.25f; // même échelle que les voies mono
    return YES;
}

// L'onde du mélange complet, volumes et solos compris, pour l'afficheur du lecteur
- (BOOL)deskMixWave:(signed char *)points count:(int)count
{
    enum { SPAN = 1024, SEARCH = 512 }; // 23 ms, calées sur un passage par zéro
    float mix[SPAN + SEARCH + 1], one[SPAN + SEARCH + 1];
    memset(mix, 0, sizeof(mix));
    
    for (int bus = 0; bus < DESK_BUSES; bus++)
    {
        float volume = bus_silenced[bus] ? 0.0f : [m_OutputUnit deskParameter:kMultiChannelMixerParam_Volume bus:(UInt32)bus];
        if (![self deskCopy:one length:SPAN + SEARCH + 1 ofBus:bus]) return NO;
        if (volume <= 0.0f) continue;
        if (bus >= DESK_MONO) volume *= 2.0f; // deskCopy ramène ces bus à l'échelle d'une voie mono
        for (int i = 0; i < SPAN + SEARCH + 1; i++) mix[i] += one[i] * volume;
    }
    
    float low = mix[0], high = mix[0];
    for (int i = 1; i < SPAN + SEARCH; i++)
    {
        if (mix[i] < low) low = mix[i];
        if (mix[i] > high) high = mix[i];
    }
    float peak = (high - low) / 2, middle = (high + low) / 2;
    float db = peak > 0.00001f ? 20.0f * log10f(peak * 4.0f) : -100.0f;
    if (db < -48.0f)
    {
        memset(points, 0, count);
        return YES;
    }
    
    int start = 0;
    for (int i = 1; i < SEARCH; i++)
        if (mix[i - 1] < middle && mix[i] >= middle) { start = i; break; }
    float gain = (0.25f + 0.75f * (db > 0.0f ? 1.0f : (db + 48.0f) / 48.0f)) / peak * 127.0f;
    for (int i = 0; i < count; i++)
    {
        float v = (mix[start + i * SPAN / count] - middle) * gain;
        points[i] = (signed char)(v > 127.0f ? 127.0f : v < -127.0f ? -127.0f : v);
    }
    return YES;
}

// Ressemblance du son avec lui-même, décalé de lag : 1 si le motif se répète exactement
static float likeness(const float *x, int length, int lag)
{
    float both = 0.0f, energy = 1e-12f;
    for (int i = 0; i < length; i++)
    {
        both += x[i] * x[i + lag];
        energy += x[i] * x[i] + x[i + lag] * x[i + lag];
    }
    return 2.0f * both / energy;
}

// Hauteur mesurée dans le son lui-même, en Hz ; 0 s'il n'y a pas de note nette (percussion, souffle, silence)
- (float)deskMeasurePitchOfBus:(int)bus
{
    enum { WINDOW = 1024, LONGEST = 1500, SPLIT = 128, STEP = 4 }; // de 29 Hz à 4,4 kHz
    float sound[WINDOW + LONGEST + 8], coarse[(WINDOW + LONGEST) / STEP + 2];
    if (![self deskCopy:sound length:WINDOW + LONGEST + 8 ofBus:bus]) return 0.0f;

    float mean = 0.0f, energy = 0.0f;
    for (int i = 0; i < WINDOW + LONGEST; i++) mean += sound[i] / (WINDOW + LONGEST);
    for (int i = 0; i < WINDOW + LONGEST + 8; i++) { sound[i] -= mean; if (i < WINDOW) energy += sound[i] * sound[i]; }
    if (energy / WINDOW < 1e-7f) return 0.0f;

    // Finement pour les aigus ; un point sur quatre, moyenné, pour les graves
    for (int i = 0; i < (WINDOW + LONGEST) / STEP; i++)
        coarse[i] = sound[i * STEP] + sound[i * STEP + 1] + sound[i * STEP + 2] + sound[i * STEP + 3];

    enum { LAGS = SPLIT + (LONGEST - SPLIT) / STEP };
    float curve[LAGS];
    for (int n = 0; n < LAGS; n++)
        curve[n] = n < 8 ? 1.0f : n < SPLIT ? likeness(sound, WINDOW, n) : likeness(coarse, WINDOW / STEP, SPLIT / STEP + n - SPLIT);

    // Le premier sommet presque aussi haut que le plus haut : c'est la période, pas l'un de ses multiples
    int n = 8;
    while (n < LAGS && curve[n] > 0.5f) n++;
    int first = n;
    float highest = 0.0f;
    for (; n < LAGS - 1; n++) if (curve[n] > highest) highest = curve[n];
    if (highest < 0.85f) return 0.0f;
    for (n = first + 1; n < LAGS - 1; n++)
        if (curve[n] >= curve[n - 1] && curve[n] >= curve[n + 1] && curve[n] > highest * 0.94f) break;
    if (n >= LAGS - 1) return 0.0f;

    // Affinage au point près, puis entre deux points
    int lag = n < SPLIT ? n : SPLIT + (n - SPLIT) * STEP, bestLag = lag;
    float best = -1.0f;
    for (int l = lag - STEP; l <= lag + STEP; l++)
    {
        if (l < 8 || l > LONGEST) continue;
        float v = likeness(sound, WINDOW, l);
        if (v > best) { best = v; bestLag = l; }
    }

    // Un bruit joué en boucle se répète aussi, mais il cesse aussitôt de se ressembler : ce n'est pas une note
    int memory = 1;
    while (memory < 32 && likeness(sound, WINDOW, memory) > 0.5f) memory++;
    if (memory * 80 < bestLag) return 0.0f;

    float before = likeness(sound, WINDOW, bestLag - 1), after = likeness(sound, WINDOW, bestLag + 1);
    float bend = before - 2 * best + after;
    float exact = bestLag + (fabsf(bend) > 1e-9f ? 0.5f * (before - after) / bend : 0.0f);
    return best > 0.85f ? 44100.0f / exact : 0.0f;
}

// L'onde réellement jouée : deux périodes de la note, ou environ 12 ms si on ne la connaît pas.
// points contient le tracé précédent : on cale le nouveau dessus, pour une image stable.
// Renvoie NO en pause : on garde alors l'image.
- (BOOL)deskScope:(signed char *)points ofBus:(int)bus hz:(float)hz
{
    float period = hz > 30.0f && hz < 11000.0f ? 44100.0f / hz : 0.0f;
    float length = period > 0.0f ? period * 2 : 512.0f;
    int needed = (int)(length + period) + 2;
    float in[DESK_FRAMES];
    if (needed > DESK_FRAMES || ![self deskCopy:in length:needed ofBus:bus]) return NO;

    float low = in[0], high = in[0];
    for (int n = 1; n < needed; n++)
    {
        if (in[n] < low) low = in[n];
        if (in[n] > high) high = in[n];
    }
    float peak = (high - low) / 2, middle = (high + low) / 2;
    float db = peak > 0.00001f ? 20.0f * log10f(peak * 16.0f) : -100.0f; // 0 dB : une voie à fond
    if (db < -48.0f)
    {
        memset(points, 0, SCOPE_POINTS);
        return YES;
    }

    // Premier tracé : on se cale sur une sinusoïde
    BOOL empty = YES;
    for (int i = 0; i < SCOPE_POINTS; i++) if (points[i]) empty = NO;

    float best = -1e9f, shift = 0.0f, wave[SCOPE_POINTS];
    int tries = period > 0.0f ? 48 : 1;
    for (int t = 0; t < tries; t++)
    {
        float from = period * t / tries, score = 0.0f;
        for (int i = 0; i < SCOPE_POINTS; i++)
        {
            float at = from + length * i / SCOPE_POINTS;
            float value = in[(int)at] - middle;
            score += value * (empty ? sinf(i * 4.0f * (float)M_PI / SCOPE_POINTS) : points[i]);
        }
        if (score > best) { best = score; shift = from; }
    }

    // Les voix faibles restent lisibles : la hauteur suit les décibels, pas l'amplitude
    float gain = (0.25f + 0.75f * (db > 0.0f ? 1.0f : (db + 48.0f) / 48.0f)) / peak * 127.0f;
    for (int i = 0; i < SCOPE_POINTS; i++)
    {
        float at = shift + length * i / SCOPE_POINTS;
        int n = (int)at;
        wave[i] = (in[n] + (in[n + 1] - in[n]) * (at - n) - middle) * gain;
        points[i] = (signed char)(wave[i] > 127.0f ? 127.0f : wave[i] < -127.0f ? -127.0f : wave[i]);
    }
    return YES;
}

// Niveau crête d'un bus autour de la position de lecture (environ 1/30 s).
// On prend la moitié de l'écart entre le plus haut et le plus bas : la composante
// continue du PSG, qui ne s'entend pas, ne fait donc pas monter le crête-mètre.
- (void)deskLevels:(float *)levels ofBus:(int)bus
{
    levels[0] = levels[1] = 0.0f;
    int size = (int)m_bufferSize;
    if (size > DESK_FRAMES) size = DESK_FRAMES;
    if (size <= 0 || !m_OutputUnit || ![m_OutputUnit isRunning]) return;

    int length = size < 1470 ? size : 1470;
    if (bus == DESK_ALL_DRUMS)
    {
        float in[1470];
        if (![self deskCopy:in length:length ofBus:bus]) return;
        float low = in[0], high = low;
        for (int n = 1; n < length; n++)
        {
            if (in[n] < low) low = in[n];
            if (in[n] > high) high = in[n];
        }
        levels[0] = levels[1] = (high - low) * 0.5f;
        return;
    }
    int start = position;
    if (start > size - length) start = size - length;
    if (start < 0) start = 0;
    int buffer = whichBuffer ? 0 : 1; // celui que lit le callback audio

    // MoonSound : les deux côtés, balance comprise
    BOOL stereo = bus >= DESK_MONO;
    int channel = stereo ? DESK_MONO + (bus - DESK_MONO) * 2 : bus;

    for (int side = 0; side < (stereo ? 2 : 1); side++)
    {
        const float *in = ch_out_f[buffer][channel + side] + start;
        float low = in[0], high = low;
        for (int n = 1; n < length; n++)
        {
            if (in[n] < low) low = in[n];
            if (in[n] > high) high = in[n];
        }
        float cut = !stereo ? 0.0f : side ? -opl4_balance[bus - DESK_MONO] : opl4_balance[bus - DESK_MONO];
        levels[side] = (high - low) * 0.5f * (cut > 0.0f ? 1.0f - cut : 1.0f);
    }
    if (!stereo) levels[1] = levels[0];
}

@end

// ---------------------------------------------------------------------------
// Description de la table
// ---------------------------------------------------------------------------
typedef enum { PagePSGSCC = 0, PageOPLL, PageOPL, PageMoonFM, PageMoonWave, DeskPageCount } DeskPage;
static NSString * const kPageNames[DeskPageCount] = { @"PSG / SCC", @"OPLL", @"OPL", @"Moon FM", @"Moon Wave" };

typedef enum { DeskPSG = 0, DeskSCC, DeskOPLL, DeskOPL, DeskMoonFM, DeskMoonWave, DeskGroupCount } DeskGroup;

typedef struct {
    const char *title, *name; // du panneau, et des tranches
    DeskPage page;
    int firstStrip; // première tranche dans la table
    int voices;     // nombre de tranches
    int firstBus;   // premier bus du mixeur
    BOOL narrow;    // tranches étroites
} DeskGroupInfo;

static const DeskGroupInfo kGroups[DeskGroupCount] = {
    { "PSG",  "PSG",  PagePSGSCC, 0,  3,  0,  NO },
    { "SCC",  "SCC",  PagePSGSCC, 3,  5,  4,  NO },
    { "OPLL", "OPLL", PageOPLL,   8,  10, 9,  NO }, // la dixième tranche est la batterie : voir kOpllDrums
    { "OPL",  "OPL",  PageOPL,    18, 10, 24, NO }, // la dixième tranche est l'ADPCM : voir kOplAdpcm
    { "MOONSOUND FM",   "FM", PageMoonFM,   28, 18, 41, YES },
    { "MOONSOUND WAVE", "W",  PageMoonWave, 46, 24, 59, YES },
};

#define DESK_STRIPS 70

// La MoonSound ne sait pas quelle note joue un échantillon. On la mesure dans le son, et on retient
// la hauteur qui revient le plus souvent : la note s'affiche ensuite tout de suite, même en plein accord.
#define GUESSES 4
typedef struct {
    float base[GUESSES];    // log2 de la fréquence, ramenée à une vitesse de lecture de 1
    int   votes[GUESSES];
} DeskTuning;
#define PSG_VOICES  3
#define SCOPES      62 // les tranches qui se suivent : OPLL (9 et la batterie), OPL (9 et l'ADPCM), MoonSound FM (18) et ondes (24)
#define SAMPLES     512
#define SCC_VOICES  5
// Le moteur calcule 0,1 à 0,2 s en avance sur ce qu'on entend : on retient les formes d'onde
// pendant quelques rafraîchissements pour qu'elles changent en même temps que le son
#define WAVE_DELAY  4
static const int kOpllDrums = 9; // sur l'OPLL, tranche 9 = les cinq percussions : bus 18 à 22, bits 9 à 13
static const int kOplAdpcm = 9; // sur l'OPL, tranche 9 = ADPCM : bus 38 (24 + 14), bit 14

// ---------------------------------------------------------------------------
// Le carré de la batterie : actif ou muet, avec un voyant, mais sans volume (sur l'OPLL, c'est la tranche DRUM)
// ---------------------------------------------------------------------------
typedef enum { PadsDrums = 0, PadsOplDrums, DeskPadSetCount } DeskPadSet;

typedef struct {
    NSString *title;
    DeskPage page;
    DeskGroup group;           // la puce qui les joue
    int first, count, columns; // première touche, nombre, touches par ligne
    CGFloat y;                 // haut du panneau
    CGFloat height, fontSize;  // d'une touche
} DeskPadSetInfo;

static const DeskPadSetInfo kPadSets[DeskPadSetCount] = {
    { @"DRUMS", PageOPLL, DeskOPLL, 0,  5,  2, 50,  62, 15 },
    { @"DRUMS", PageOPL,  DeskOPL,  5,  5,  2, 50,  62, 15 },
};
#define DESK_PADS 10

// Batteries de l'OPLL puis de l'OPL. Attention : l'ordre des masques n'est pas celui des bus.
static const struct { NSString *name; int bus; int bit; } kDrums[DESK_PADS] = {
    { @"BD",  18, 13 }, { @"SD",  20, 12 }, { @"TOM", 21, 11 }, { @"CYM", 22, 10 }, { @"HH",  19, 9 },
    { @"BD",  33, 13 }, { @"SD",  35, 12 }, { @"TOM", 36, 11 }, { @"CYM", 37, 10 }, { @"HH",  34, 9 },
};

typedef enum { PartNone = 0, PartOn, PartSolo, PartWave, PartPan, PartFader, PartInvert } DeskPart;

typedef struct {
    float volume;   // gain du mixeur, 0 à 1
    float pan;      // -1 à 1
    BOOL  on;
    BOOL  solo;     // jamais enregistré
    BOOL  silenced; // une autre tranche est en solo
    float level[2]; // dB affichés, après le fader : gauche et droite, ou [0] seul en mono
    float hold[2];  // dB du repère de crête
    int   holdTime[2];
} DeskStrip;

// Géométrie (la vue est retournée : y descend)
static const CGFloat kMargin = 14, kGap = 14, kStripW = 66, kNarrowW = 52, kHeaderH = 36, kPad = 8;
static const CGFloat kTop = 50, kViewH = 540; // kTop : haut des panneaux, sous les onglets
static const CGFloat kOnY = 108, kSoloY = 133, kPanY = 224, kFaderY = 270, kFaderH = 210, kValueY = 488;
static const CGFloat kWaveY = 156, kWaveH = 42; // formes d'onde du PSG et du SCC
static const CGFloat kPadW = 62, kPadGap = 8, kRowGap = 6;
static const float   kFloorDb = -42.0f; // bas du crête-mètre
static const float   kFullScale = 16.0f; // une voie seule à fond ne dépasse pas 1/16 : 0 dB = cette voie à fond
static const float   kMoonScale = 8.0f;  // une voie MoonSound peut monter plus haut : 0 dB = 1/8
static const float   kFps = 30.0f;
static const float   kFallDb = 50.0f;    // chute du crête-mètre, en dB par seconde (toute l'échelle en 0,84 s)
static const float   kHoldTime = 0.50f;  // durée pendant laquelle le repère de crête reste en place, en secondes

static float gainToDb(float gain) { return gain > 0.00001f ? 20.0f * log10f(gain) : -100.0f; }
// Course du fader : le carré donne -12 dB à mi-hauteur, plus précis qu'une course linéaire
static float gainToTravel(float gain) { return sqrtf(gain < 0.0f ? 0.0f : gain > 1.0f ? 1.0f : gain); }
static float travelToGain(float travel) { return travel * travel; }

static NSColor *rgb(int hex, CGFloat alpha)
{
    return [NSColor colorWithCalibratedRed:((hex >> 16) & 255) / 255.0
                                     green:((hex >> 8) & 255) / 255.0
                                      blue:(hex & 255) / 255.0 alpha:alpha];
}

// ---------------------------------------------------------------------------
// Un crête-mètre : une petite vue à part, seule à être redessinée pendant la lecture
// ---------------------------------------------------------------------------
static const int kSegments = 35;

@interface mixingDeskMeter : NSView
{
    int bars;       // 1, ou 2 pour gauche et droite
    int lit[2];     // segments allumés
    int hold[2];    // segment du repère de crête, -1 : aucun
}
- (id)initWithFrame:(NSRect)frame bars:(int)count;
- (void)showBar:(int)bar lit:(int)newLit hold:(int)newHold;
@end

@implementation mixingDeskMeter

- (id)initWithFrame:(NSRect)frame bars:(int)count
{
    self = [super initWithFrame:frame];
    if (self) { bars = count; hold[0] = hold[1] = -1; }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; } // les clics vont à la table

- (void)showBar:(int)bar lit:(int)newLit hold:(int)newHold
{
    if (newLit == lit[bar] && newHold == hold[bar]) return;
    lit[bar] = newLit;
    hold[bar] = newHold;
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty
{
    [rgb(0x0d0f12, 1) set];
    NSRectFill([self bounds]);

    CGFloat step = kFaderH / kSegments, width = ([self bounds].size.width - 2) / bars - 2;
    for (int b = 0; b < bars; b++)
    {
        for (int i = 0; i < kSegments; i++)
        {
            float db = kFloorDb - kFloorDb * (i + 1) / kSegments;
            [rgb(db > -6.0f ? 0xffc83d : 0x3ddc84, (i < lit[b] || i == hold[b]) ? 1.0 : 0.13) set];
            NSRectFillUsingOperation(NSMakeRect(2 + b * (width + 2), 2 + kFaderH - (i + 1) * step, width, step - 1.5), NSCompositingOperationSourceOver);
        }
    }
}

@end

// ---------------------------------------------------------------------------
// Le voyant d'un tambour : il s'allume quand on frappe
// ---------------------------------------------------------------------------
@interface mixingDeskLamp : NSView
{
    int glow; // 0 à 8
}
- (void)showGlow:(int)newGlow;
@end

@implementation mixingDeskLamp

- (NSView *)hitTest:(NSPoint)point { return nil; }

- (void)showGlow:(int)newGlow
{
    if (newGlow == glow) return;
    glow = newGlow;
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    [rgb(0x0d0f12, 1) set];
    [[NSBezierPath bezierPathWithRoundedRect:b xRadius:3 yRadius:3] fill];
    [rgb(0xffc83d, 0.15 + 0.85 * glow / 8.0) set];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 1, 1) xRadius:2 yRadius:2] fill];
}

@end

// ---------------------------------------------------------------------------
// La note jouée, en bas à droite d'un cadre. A4 = la à 440 Hz.
// ---------------------------------------------------------------------------
static int noteOfHz(float hz)
{
    int note = hz > 0.0f ? (int)lroundf(69.0f + 12.0f * log2f(hz / 440.0f)) : -1;
    return note > 127 ? -1 : note;
}

static void drawNote(int note, NSRect bounds, BOOL dim)
{
    if (note < 0) return;
    static NSString * const names[12] = { @"C", @"C#", @"D", @"D#", @"E", @"F", @"F#", @"G", @"G#", @"A", @"A#", @"B" };
    NSString *text = [NSString stringWithFormat:@"%@%d", names[note % 12], note / 12 - 1];
    NSDictionary *style = [NSDictionary dictionaryWithObjectsAndKeys:[NSFont boldSystemFontOfSize:9], NSFontAttributeName,
                           dim ? rgb(0xa9b0ba, 1) : rgb(0xffffff, 1), NSForegroundColorAttributeName, nil];
    NSSize size = [text sizeWithAttributes:style];
    NSRect label = NSMakeRect(bounds.size.width - size.width - 5, bounds.size.height - size.height - 1, size.width + 4, size.height);
    [rgb(0x0d0f12, 0.8) set];
    NSRectFillUsingOperation(label, NSCompositingOperationSourceOver);
    [text drawAtPoint:NSMakePoint(label.origin.x + 2, label.origin.y) withAttributes:style];
}

// ---------------------------------------------------------------------------
// La forme d'onde d'une voie du SCC : 32 valeurs de -128 à 127
// ---------------------------------------------------------------------------
@interface mixingDeskWave : NSView
{
    DeskSccState state;
    int  note;
    BOOL dim; // voie qu'on n'entend pas
}
- (void)showState:(const DeskSccState *)newState dim:(BOOL)newDim;
@end

@implementation mixingDeskWave

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }

// Combien de fois le même motif se répète dans les 32 valeurs. Deux cycles dessinés sonnent une octave plus haut.
static int cyclesInWave(const signed char *wave)
{
    for (int cycles = 16; cycles > 1; cycles /= 2)
    {
        int i = 0, length = 32 / cycles;
        while (i < 32 && abs(wave[i] - wave[i % length]) <= 2) i++;
        if (i == 32) return cycles;
    }
    return 1;
}

// L'onde plate ne sonne pas
static BOOL isFlat(const signed char *wave)
{
    for (int i = 1; i < 32; i++) if (wave[i] != wave[0]) return NO;
    return YES;
}

static float sccHz(const DeskSccState *state)
{
    if (state->period <= 8 || isFlat(state->wave)) return 0.0f;
    return 3579545.0f / 32 / (state->period + 1) * cyclesInWave(state->wave);
}

- (void)showState:(const DeskSccState *)newState dim:(BOOL)newDim
{
    // La hauteur change sans cesse avec le vibrato : seule la note affichée compte
    int newNote = noteOfHz(sccHz(newState));
    if (newDim == dim && newNote == note && memcmp(state.wave, newState->wave, sizeof(state.wave)) == 0) return;
    state = *newState;
    note = newNote;
    dim = newDim;
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    [rgb(0x0d0f12, 1) set];
    NSRectFill(b);

    CGFloat step = (b.size.width - 4) / 32, middle = b.size.height / 2, scale = (b.size.height - 3) / 256;
    int color = dim ? 0x6b7480 : 0x4fb7ff;
    NSBezierPath *line = [NSBezierPath bezierPath];
    [rgb(color, 0.3) set];

    for (int i = 0; i < 32; i++)
    {
        CGFloat x = 2 + i * step, y = middle - state.wave[i] * scale;
        NSRectFillUsingOperation(NSMakeRect(x, fmin(y, middle), step, fabs(y - middle)), NSCompositingOperationSourceOver);
        if (i == 0) [line moveToPoint:NSMakePoint(x, y)]; else [line lineToPoint:NSMakePoint(x, y)];
        [line lineToPoint:NSMakePoint(x + step, y)];
    }
    [rgb(color, 1) set];
    [line setLineWidth:1];
    [line stroke];
    drawNote(note, b, dim);
}

@end

// ---------------------------------------------------------------------------
// Une voie du PSG : son carré, son bruit ou son enveloppe, et la note jouée
// ---------------------------------------------------------------------------
#define PSG_CLOCK 1789772.5f

// La hauteur entendue : celle du carré, ou celle de l'enveloppe quand elle tourne assez vite pour devenir un son
static float psgHz(const DeskPsgState *state, float *toneHz, float *envHz)
{
    *toneHz = state->tone && state->period > 8 ? PSG_CLOCK / 16 / state->period : 0.0f; // au-delà de 12 kHz : muet
    BOOL doubled = (state->shape & 11) == 10; // triangle : deux rampes par cycle
    *envHz = state->envelope && (state->shape == 8 || state->shape == 12 || doubled)
           ? PSG_CLOCK / 256 / (state->envPeriod ? state->envPeriod : 1) / (doubled ? 2 : 1) : 0.0f;
    if (*envHz < 25.0f || *envHz > 12000.0f) *envHz = 0.0f;
    if (!state->volume && !state->envelope) return 0.0f;
    return *toneHz > 0.0f ? *toneHz : *envHz;
}

@interface mixingDeskPsg : NSView
{
    DeskPsgState state;
    BOOL dim;
}
- (void)showState:(const DeskPsgState *)newState dim:(BOOL)newDim;
@end

@implementation mixingDeskPsg

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }

- (void)showState:(const DeskPsgState *)newState dim:(BOOL)newDim
{
    if (newDim == dim && memcmp(&state, newState, sizeof(state)) == 0) return;
    state = *newState;
    dim = newDim;
    [self setNeedsDisplay:YES];
}

// Hauteur de l'enveloppe, de 0 à 1, à l'instant t (en périodes). Voir le registre 13.
- (float)envelopeAt:(float)t
{
    int cycle = (int)t;
    BOOL attack = state.shape >> 2 & 1, goesOn = state.shape >> 3 & 1, alternate = state.shape >> 1 & 1, hold = state.shape & 1;

    if (cycle > 0 && !goesOn) return 0.0f;                                  // une fois, puis silence
    if (cycle > 0 && hold) return attack != alternate ? 1.0f : 0.0f;        // une fois, puis fixe
    BOOL up = attack != (alternate && (cycle & 1));
    float phase = t - cycle;
    return up ? phase : 1.0f - phase;
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    [rgb(0x0d0f12, 1) set];
    NSRectFill(b);

    float toneHz, envHz, hz = psgHz(&state, &toneHz, &envHz);
    BOOL audible = (state.volume > 0 || state.envelope) && (toneHz > 0.0f || state.noise || envHz > 0.0f);
    int note = noteOfHz(hz);

    int color = dim ? 0x6b7480 : 0xff9a4d;
    CGFloat width = b.size.width - 4, middle = b.size.height / 2, height = (b.size.height - 6) / 2;
    int columns = (int)width * 2; // un demi-point : un pixel sur un écran Retina
    float cycles = note < 0 ? 0.0f : fminf(fmaxf(1.5f + (note - 36) / 10.0f, 1.5f), 9.0f); // plus c'est aigu, plus c'est serré
    int grain = 2 + state.noisePeriod / 12; // plus le bruit est grave, plus les paliers sont larges
    unsigned seed = 0x2f6b;
    float random = 0.0f;

    NSBezierPath *line = [NSBezierPath bezierPath];
    [rgb(color, 0.3) set];
    CGFloat lastY = middle;
    [line moveToPoint:NSMakePoint(2, middle)];

    for (int i = 0; i < columns; i++)
    {
        float t = (float)i / columns, value = 0.0f;
        if (i % grain == 0) { seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5; random = (float)(seed >> 8 & 255) / 127.5f - 1.0f; }

        if (audible)
        {
            float phase = t * cycles;
            float square = phase - (int)phase < 0.5f ? 1.0f : -1.0f;
            float level = state.envelope ? [self envelopeAt:t * 3.0f] : 0.15f + 0.85f * state.volume / 15.0f;

            if (toneHz > 0.0f && state.noise) value = square * (0.55f + 0.45f * fabsf(random)) * level;
            else if (toneHz > 0.0f)           value = square * level;
            else if (state.noise)             value = random * level;
            else                              value = level * 2.0f - 1.0f; // l'enveloppe seule est l'onde
        }

        CGFloat x = 2 + i * 0.5, y = middle - value * height;
        NSRectFillUsingOperation(NSMakeRect(x, fmin(y, middle), 0.5, fabs(y - middle)), NSCompositingOperationSourceOver);
        if (y != lastY) [line lineToPoint:NSMakePoint(x, lastY)], [line lineToPoint:NSMakePoint(x, y)];
        lastY = y;
    }
    [line lineToPoint:NSMakePoint(2 + width, lastY)];
    [rgb(color, 1) set];
    [line setLineWidth:1];
    [line stroke];

    drawNote(note, b, dim);
}

@end

// ---------------------------------------------------------------------------
// Une voie FM : son instrument, l'onde réellement jouée, et la note
// ---------------------------------------------------------------------------
@interface mixingDeskScope : NSView
{
    signed char points[SCOPE_POINTS];
    NSString *title;
    int  note, color;
    BOOL dim, titled;
}
- (id)initWithFrame:(NSRect)frame color:(int)hex titled:(BOOL)hasTitle;
- (void)showBus:(int)bus state:(const DeskFmState *)state engine:(kssObject *)engine dim:(BOOL)newDim;
@end

@implementation mixingDeskScope

- (id)initWithFrame:(NSRect)frame color:(int)hex titled:(BOOL)hasTitle
{
    self = [super initWithFrame:frame];
    if (self) { color = hex; titled = hasTitle; note = -1; title = @""; }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }

// Le nom de l'instrument, coupé s'il ne tient pas dans le cadre
- (NSString *)titleOf:(const DeskFmState *)state
{
    if (state->patched) return state->patched < 0 ? @"" : [patchBay instrumentOfTrack:state->track];
    if (state->sampleRate > 0.0f) return [NSString stringWithFormat:@"%.1f kHz", state->sampleRate / 1000.0f];
    if (state->instrument > 15) return L(@"Drums");
    if (state->sample > 384) return [NSString stringWithFormat:@"RAM %d", state->sample - 385]; // déposé par le morceau
    if (state->sample > 0) return [patchBay instrumentOfTone:state->sample - 1];
    if (state->fourOp == 2) return @"(4-OP)"; // ses opérateurs servent à une autre voie
    return state->hz > 0.0f ? [patchBay instrumentOfTrack:state->track] : @"";
}

- (NSString *)fit:(NSString *)text
{
    NSDictionary *style = [NSDictionary dictionaryWithObject:[NSFont systemFontOfSize:9] forKey:NSFontAttributeName];
    CGFloat width = [self bounds].size.width - 1;
    if ([text sizeWithAttributes:style].width <= width) return text;
    while ([text length] > 2 && [[text stringByAppendingString:@"\u2026"] sizeWithAttributes:style].width > width)
        text = [text substringToIndex:[text length] - 1];
    return [text stringByAppendingString:@"\u2026"];
}

- (void)showBus:(int)bus state:(const DeskFmState *)state engine:(kssObject *)engine dim:(BOOL)newDim
{
    signed char newPoints[SCOPE_POINTS];
    memcpy(newPoints, points, sizeof(points));
    if (![engine deskScope:newPoints ofBus:bus hz:state->hz] && newDim == dim) return;

    BOOL silent = YES;
    for (int i = 0; i < SCOPE_POINTS; i++) if (newPoints[i]) silent = NO;
    int newNote = silent ? -1 : noteOfHz(state->hz);
    NSString *newTitle = titled ? [self fit:[self titleOf:state]] : @"";

    if (newDim == dim && newNote == note && [newTitle isEqualToString:title] && memcmp(points, newPoints, sizeof(points)) == 0) return;
    memcpy(points, newPoints, sizeof(points));
    NSString *copy = [newTitle copy];
#if !__has_feature(objc_arc)
    [title release];
#endif
    title = copy;
    note = newNote;
    dim = newDim;
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    [rgb(0x0d0f12, 1) set];
    NSRectFill(b);

    int shade = dim ? 0x6b7480 : color;
    CGFloat top = titled ? 11 : 0, step = (b.size.width - 4) / (SCOPE_POINTS - 1), middle = top + (b.size.height - top) / 2;
    CGFloat scale = (b.size.height - top - 4) / 2 / 127;
    NSBezierPath *line = [NSBezierPath bezierPath], *area = [NSBezierPath bezierPath];
    [area moveToPoint:NSMakePoint(2, middle)];
    for (int i = 0; i < SCOPE_POINTS; i++)
    {
        NSPoint p = NSMakePoint(2 + i * step, middle - points[i] * scale);
        if (i == 0) [line moveToPoint:p]; else [line lineToPoint:p];
        [area lineToPoint:p];
    }
    [area lineToPoint:NSMakePoint(b.size.width - 2, middle)];
    [area closePath];
    [rgb(shade, 0.25) set];
    [area fill];
    [rgb(shade, 1) set];
    [line setLineWidth:1.2];
    [line stroke];

    NSDictionary *style = [NSDictionary dictionaryWithObjectsAndKeys:[NSFont systemFontOfSize:9], NSFontAttributeName,
                           rgb(dim ? 0x8d95a0 : 0xd6dae0, 1), NSForegroundColorAttributeName, nil];
    NSSize size = [title sizeWithAttributes:style];
    [title drawAtPoint:NSMakePoint(round((b.size.width - size.width) / 2), 0) withAttributes:style];
    drawNote(note, b, dim);
}

@end

// ---------------------------------------------------------------------------
// Commun à toutes les fenêtres de la table
// ---------------------------------------------------------------------------
static BOOL soloOn[DESK_STRIPS];
static DeskTuning tunings[SAMPLES]; // hauteur de chaque échantillon de la MoonSound, apprise en écoutant
static long songKey;
static int  listenTo;               // prochaine voie à mesurer

static BOOL detachedPage[DeskPageCount]; // écrans sortis de la fenêtre principale

static BOOL anySolo(void)
{
    for (int i = 0; i < DESK_STRIPS; i++) if (soloOn[i]) return YES;
    return NO;
}

@interface mixingDesk (Detaching)
- (mixingDesk *)detachPage:(DeskPage)page;
- (void)followMouse:(NSPoint)screen;
- (BOOL)dockIfOverMain:(NSPoint)screen;
@end

// ---------------------------------------------------------------------------
@interface mixingDeskView : NSView
{
    kssObject *engine;
    DeskPage  page;
    mixingDeskMeter *meters[DESK_STRIPS];
    mixingDeskLamp  *lamps[DESK_PADS];
    mixingDeskWave  *waves[SCC_VOICES];
    DeskSccState waveLog[WAVE_DELAY][SCC_VOICES]; // derniers états lus
    mixingDeskPsg  *squares[PSG_VOICES];
    DeskPsgState psgLog[WAVE_DELAY][PSG_VOICES];
    mixingDeskScope *liveScopes[PSG_VOICES + SCC_VOICES]; // vrai son du PSG et du SCC
    BOOL      psgLive, sccLive;    // NO : ce que disent les registres ; YES : l'oscilloscope
    mixingDeskScope *scopes[SCOPES];
    DeskFmState fmLog[WAVE_DELAY][SCOPES];
    int       waveTick;
    float     padLevel[DESK_PADS]; // dB
    BOOL      padOn[DESK_PADS];
    DeskStrip strips[DESK_STRIPS];
    BOOL      alone;      // fenêtre détachée : un seul écran
    BOOL      soloShown;  // le bouton CLEAR SOLO est affiché
    int       dragTab;    // onglet tenu par la souris, -1 : aucun
    mixingDesk *floating; // fenêtre qu'on vient de détacher et qui suit la souris
    int       dragStrip;
    DeskPart  dragPart;
    NSPoint   dragFrom;
    float     dragValue;
}
+ (NSSize)sizeOfPage:(DeskPage)page;
- (id)initWithEngine:(kssObject *)anEngine page:(DeskPage)firstPage alone:(BOOL)isAlone;
- (DeskPage)page;
- (BOOL)alone;
- (void)showPage:(DeskPage)newPage;
- (void)refresh;
- (BOOL)isIdle;
- (void)clearSolo;
@end

@implementation mixingDeskView

static CGFloat stripWidth(int group) { return kGroups[group].narrow ? kNarrowW : kStripW; }

+ (NSSize)sizeOfPage:(DeskPage)page
{
    CGFloat w = kMargin * 2 - kGap;
    for (int g = 0; g < DeskGroupCount; g++)
        if (kGroups[g].page == page) w += kGroups[g].voices * stripWidth(g) + kPad * 2 + kGap;
    CGFloat pads = 0;
    for (int p = 0; p < DeskPadSetCount; p++)
        if (kPadSets[p].page == page) pads = kPadSets[p].columns * (kPadW + kPadGap) + 16 + kGap;
    return NSMakeSize(w + pads, kViewH);
}

- (DeskPage)page { return page; }
- (BOOL)alone { return alone; }

- (id)initWithEngine:(kssObject *)anEngine page:(DeskPage)firstPage alone:(BOOL)isAlone
{
    NSSize size = [mixingDeskView sizeOfPage:firstPage];
    self = [super initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
    if (self)
    {
        engine = anEngine;
        alone = isAlone;
        dragStrip = dragTab = -1;
#ifdef __APPLE__
        [self setWantsLayer:YES]; // table, crête-mètres et voyants ont chacun leur image
#endif
        for (int i = 0; i < DESK_STRIPS; i++)
        {
            BOOL stereo = [self busOfStrip:i] >= DESK_MONO;
            meters[i] = [[mixingDeskMeter alloc] initWithFrame:NSMakeRect([self faderCenterOfStrip:i] + (stereo ? 15 : 20), kFaderY - 2,
                                                                          stereo ? 18 : 14, kFaderH + 3)
                                                          bars:(stereo ? 2 : 1)];
            [self addSubview:meters[i]];
        }
        for (int i = 0; i < DESK_PADS; i++)
        {
            NSRect pad = [self rectOfPad:i];
            lamps[i] = [[mixingDeskLamp alloc] initWithFrame:NSMakeRect(pad.origin.x + 12, NSMaxY(pad) - 13, pad.size.width - 24, 6)];
            [self addSubview:lamps[i]];
        }
        for (int v = 0; v < PSG_VOICES; v++)
        {
            NSRect r = [self rectOfPart:PartSolo strip:kGroups[DeskPSG].firstStrip + v];
            squares[v] = [[mixingDeskPsg alloc] initWithFrame:NSMakeRect(r.origin.x, kWaveY, r.size.width, kWaveH)];
            [self addSubview:squares[v]];
        }
        for (int v = 0; v < SCC_VOICES; v++)
        {
            NSRect r = [self rectOfPart:PartSolo strip:kGroups[DeskSCC].firstStrip + v];
            waves[v] = [[mixingDeskWave alloc] initWithFrame:NSMakeRect(r.origin.x, kWaveY, r.size.width, kWaveH)];
            [self addSubview:waves[v]];
        }
        // Un clic sur le cadre passe des registres à l'oscilloscope, et inversement
        for (int v = 0; v < PSG_VOICES + SCC_VOICES; v++)
        {
            liveScopes[v] = [[mixingDeskScope alloc] initWithFrame:[self rectOfPart:PartWave strip:v]
                                                             color:(v < PSG_VOICES ? 0xff9a4d : 0x4fb7ff)
                                                            titled:NO];
            [self addSubview:liveScopes[v]];
        }
        for (int v = 0; v < SCOPES; v++)
        {
            NSRect r = [self rectOfPart:PartSolo strip:kGroups[DeskOPLL].firstStrip + v];
            scopes[v] = [[mixingDeskScope alloc] initWithFrame:NSMakeRect(r.origin.x, kWaveY, r.size.width, kWaveH)
                                                         color:(v < 10 ? 0xb48cff : v < 20 ? 0xff7eb0 : v < 38 ? 0x5fe0d0 : 0xa8dc5a)
                                                        titled:YES];
            [self addSubview:scopes[v]];
        }
        [self showPage:firstPage];
    }
    return self;
}

- (void)showWaveViews
{
    BOOL visible = page == kGroups[DeskPSG].page; // PSG et SCC partagent le même écran
    for (int v = 0; v < PSG_VOICES; v++) [squares[v] setHidden:!visible || psgLive];
    for (int v = 0; v < SCC_VOICES; v++) [waves[v] setHidden:!visible || sccLive];
    for (int v = 0; v < PSG_VOICES + SCC_VOICES; v++)
        [liveScopes[v] setHidden:!visible || !(v < PSG_VOICES ? psgLive : sccLive)];
}

- (void)toggleWaveOfGroup:(DeskGroup)group
{
    BOOL psg = group == DeskPSG, live = psg ? (psgLive = !psgLive) : (sccLive = !sccLive);
    [[NSUserDefaults standardUserDefaults] setBool:live forKey:(psg ? @"mixingDeskPsgScope" : @"mixingDeskSccScope")];
    [self showWaveViews];
}

- (void)showPage:(DeskPage)newPage
{
    page = newPage;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults]; // peut avoir changé dans une autre fenêtre
    psgLive = [defaults boolForKey:@"mixingDeskPsgScope"];
    sccLive = [defaults objectForKey:@"mixingDeskSccScope"] ? [defaults boolForKey:@"mixingDeskSccScope"] : YES;
    dragStrip = -1;
    dragPart = PartNone;
    for (int i = 0; i < DESK_STRIPS; i++)
    {
        for (int b = 0; b < 2; b++)
        {
            strips[i].level[b] = strips[i].hold[b] = kFloorDb;
            [meters[i] showBar:b lit:0 hold:-1];
        }
        [meters[i] setHidden:kGroups[[self groupOfStrip:i voice:NULL]].page != page];
    }
    [self showWaveViews];
    for (int v = 0; v < SCOPES; v++)
        [scopes[v] setHidden:kGroups[[self groupOfStrip:kGroups[DeskOPLL].firstStrip + v voice:NULL]].page != page];
    for (int i = 0; i < DESK_PADS; i++)
    {
        padLevel[i] = kFloorDb;
        [lamps[i] showGlow:0];
        [lamps[i] setHidden:kPadSets[[self setOfPad:i]].page != page];
    }
    [self setNeedsDisplay:YES];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

#pragma mark Correspondances

- (DeskGroup)groupOfStrip:(int)strip voice:(int *)voice
{
    int g = DeskGroupCount - 1;
    while (strip < kGroups[g].firstStrip) g--;
    if (voice) *voice = strip - kGroups[g].firstStrip;
    return (DeskGroup)g;
}

- (int)busOfVoice:(int)voice group:(DeskGroup)group
{
    if (group == DeskOPL && voice == kOplAdpcm) return kGroups[group].firstBus + 14;
    return kGroups[group].firstBus + voice;
}

- (UInt32)busOfStrip:(int)strip
{
    int voice;
    DeskGroup g = [self groupOfStrip:strip voice:&voice];
    return (UInt32)[self busOfVoice:voice group:g];
}

- (BOOL)isDrums:(int)strip { return strip == kGroups[DeskOPLL].firstStrip + kOpllDrums; }
- (int)busesOfStrip:(int)strip { return [self isDrums:strip] ? DESK_DRUM_BUSES : 1; } // ils se suivent à partir de busOfStrip
- (int)soundOfStrip:(int)strip { return [self isDrums:strip] ? DESK_ALL_DRUMS : (int)[self busOfStrip:strip]; } // ce qu'on y entend

// Les onglets restants se resserrent quand on en détache un
- (BOOL)hasTab:(int)tab
{
    return alone ? tab == (int)page : !detachedPage[tab];
}

- (NSRect)rectOfTab:(int)tab
{
    int place = 0;
    if (![self hasTab:tab]) return NSZeroRect;
    for (int t = 0; t < tab; t++) if ([self hasTab:t]) place++;
    return NSMakeRect(kMargin + place * 98, 13, 92, 26);
}

// En haut à droite, seulement quand un solo est actif
- (NSRect)clearSoloRect
{
    return NSMakeRect([mixingDeskView sizeOfPage:page].width - kMargin - 76, 13, 76, 26);
}

- (NSRect)rectOfGroup:(int)group
{
    CGFloat x = kMargin;
    for (int g = 0; g < group; g++)
        if (kGroups[g].page == kGroups[group].page) x += kGroups[g].voices * stripWidth(g) + kPad * 2 + kGap;
    return NSMakeRect(x, kTop, kGroups[group].voices * stripWidth(group) + kPad * 2, kViewH - kTop - kMargin);
}

- (DeskPadSet)setOfPad:(int)pad
{
    int p = DeskPadSetCount - 1;
    while (pad < kPadSets[p].first) p--;
    return (DeskPadSet)p;
}

- (NSRect)rectOfPadSet:(int)set
{
    const DeskPadSetInfo *s = &kPadSets[set];
    CGFloat w = s->columns * (kPadW + kPadGap) + 16;
    int rows = (s->count + s->columns - 1) / s->columns;
    return NSMakeRect([mixingDeskView sizeOfPage:s->page].width - kMargin - w, s->y, w, kHeaderH + 18 + rows * s->height + (rows - 1) * kRowGap);
}

- (NSRect)rectOfPad:(int)pad
{
    DeskPadSet set = [self setOfPad:pad];
    const DeskPadSetInfo *s = &kPadSets[set];
    NSRect r = [self rectOfPadSet:set];
    int n = pad - s->first;
    BOOL wide = n == s->count - 1 && s->count % s->columns; // une dernière touche seule prend toute la ligne (HH)
    return NSMakeRect(r.origin.x + 12 + (n % s->columns) * (kPadW + kPadGap), r.origin.y + kHeaderH + 6 + (n / s->columns) * (s->height + kRowGap),
                      wide ? kPadW * s->columns + kPadGap * (s->columns - 1) : kPadW, s->height);
}

- (NSRect)invertRectOfPadSet:(int)set
{
    NSRect r = [self rectOfPadSet:set];
    return NSMakeRect(NSMaxX(r) - 72, r.origin.y + 8, 60, 22);
}

- (CGFloat)xOfStrip:(int)strip
{
    int voice;
    DeskGroup g = [self groupOfStrip:strip voice:&voice];
    return [self rectOfGroup:g].origin.x + kPad + voice * stripWidth(g);
}

- (CGFloat)widthOfStrip:(int)strip
{
    return stripWidth([self groupOfStrip:strip voice:NULL]);
}

- (CGFloat)faderCenterOfStrip:(int)strip
{
    return [self xOfStrip:strip] + ([self widthOfStrip:strip] < kStripW ? 17 : 23);
}

- (NSRect)invertRectOfGroup:(int)group
{
    NSRect r = [self rectOfGroup:group];
    return NSMakeRect(NSMaxX(r) - 70, r.origin.y + 8, 60, 22);
}

- (NSRect)rectOfPart:(DeskPart)part strip:(int)strip
{
    CGFloat x = [self xOfStrip:strip], w = [self widthOfStrip:strip], side = w < kStripW ? 4 : 7;
    switch (part)
    {
        case PartOn:    return NSMakeRect(x + side, kOnY, w - side * 2, 22);
        case PartSolo:  return NSMakeRect(x + side, kSoloY, w - side * 2, 18);
        case PartWave:  return NSMakeRect(x + side, kWaveY, w - side * 2, kWaveH);
        case PartPan:   return NSMakeRect(x + w / 2 - 19, kPanY - 19, 38, 38);
        case PartFader: return NSMakeRect([self faderCenterOfStrip:strip] - 15, kFaderY - 8, 30, kFaderH + 16);
        default:        return NSZeroRect;
    }
}

#pragma mark Masques (bit à 1 = muet)

- (NSInteger)maskOfGroup:(DeskGroup)group
{
    switch (group)
    {
        case DeskPSG:  return [engine psgMask];
        case DeskSCC:  return [engine sccMask];
        case DeskOPLL: return [engine opllMask];
        case DeskMoonFM:   return [engine opl4FmMask];
        case DeskMoonWave: return [engine opl4WaveMask];
        default:       return [engine oplMask];
    }
}

- (void)setMask:(NSInteger)mask ofGroup:(DeskGroup)group
{
    NSString *key;
    switch (group)
    {
        case DeskPSG:  [engine setPsgMask:mask];  key = @"psgMask";  break;
        case DeskSCC:  [engine setSccMask:mask];  key = @"sccMask";  break;
        case DeskOPLL: [engine setOpllMask:mask]; key = @"opllMask"; break;
        case DeskMoonFM:   [engine setOpl4FmMask:mask];   key = @"opl4FmMask";   break;
        case DeskMoonWave: [engine setOpl4WaveMask:mask]; key = @"opl4WaveMask"; break;
        default:       [engine setOplMask:mask];  key = @"oplMask";  break;
    }
    [[NSUserDefaults standardUserDefaults] setInteger:mask forKey:key];
}

- (NSInteger)bitsOfVoice:(int)voice group:(DeskGroup)group
{
    if (group == DeskOPL && voice == kOplAdpcm) return 1 << 14;
    if (group == DeskOPLL && voice == kOpllDrums) return 31 << 9;
    NSInteger bits = 1 << voice;
    // PSG : un masque pour le carré, un autre pour le bruit. Le emu2149 d'origine ignore le second
    // et coupe toute la voie avec le premier : ceci convient donc aux deux versions.
    if (group == DeskPSG) bits |= 1 << (voice + 3);
    return bits;
}

- (int)bitOfPad:(int)pad
{
    return kDrums[pad].bit;
}

- (void)togglePad:(int)pad
{
    DeskGroup group = kPadSets[[self setOfPad:pad]].group;
    [self setMask:[self maskOfGroup:group] ^ (1 << [self bitOfPad:pad]) ofGroup:group];
}

- (void)invertPadSet:(int)set
{
    const DeskPadSetInfo *s = &kPadSets[set];
    NSInteger bits = 0;
    for (int i = 0; i < s->count; i++) bits |= 1 << [self bitOfPad:s->first + i];
    [self setMask:[self maskOfGroup:s->group] ^ bits ofGroup:s->group];
}

- (void)toggleVoice:(int)strip
{
    int voice;
    DeskGroup g = [self groupOfStrip:strip voice:&voice];
    NSInteger bits = [self bitsOfVoice:voice group:g], mask = [self maskOfGroup:g];
    [self setMask:((mask & bits) == bits ? mask & ~bits : mask | bits) ofGroup:g];
}

#pragma mark Solo

// Dès qu'une tranche est en solo, seules les tranches en solo s'entendent, toutes puces et toutes fenêtres confondues.
// Les mutes ne sont pas modifiés : on les retrouve en quittant le solo.
- (void)applySolo
{
    BOOL any = anySolo();
    for (int b = 0; b < DESK_BUSES; b++) bus_silenced[b] = any;
    for (int i = 0; i < DESK_STRIPS; i++)
        for (int b = 0; soloOn[i] && b < [self busesOfStrip:i]; b++) bus_silenced[[self busOfStrip:i] + b] = NO;
    [self refreshSolo];
}

// Les solos peuvent venir d'une autre fenêtre
- (void)refreshSolo
{
    BOOL any = anySolo();
    for (int i = 0; i < DESK_STRIPS; i++)
    {
        BOOL silenced = any && !soloOn[i];
        if (strips[i].solo == soloOn[i] && strips[i].silenced == silenced) continue;
        strips[i].solo = soloOn[i];
        strips[i].silenced = silenced;
        if (kGroups[[self groupOfStrip:i voice:NULL]].page == page)
            [self setNeedsDisplayInRect:NSMakeRect([self xOfStrip:i], kTop + kHeaderH, [self widthOfStrip:i], kViewH - kTop - kMargin - kHeaderH)];
    }
    if (soloShown != any)
    {
        soloShown = any;
        [self setNeedsDisplayInRect:[self clearSoloRect]];
    }
}

- (void)toggleSolo:(int)strip
{
    soloOn[strip] = !soloOn[strip];
    if (soloOn[strip] && !strips[strip].on) [self toggleVoice:strip]; // un solo muet n'aurait pas de sens
    [self applySolo];
}

- (void)clearSolo
{
    if (!anySolo()) return;
    memset(soloOn, 0, sizeof(soloOn));
    [self applySolo];
}

- (void)invertGroup:(DeskGroup)group
{
    NSInteger mask = [self maskOfGroup:group];
    for (int v = 0; v < kGroups[group].voices; v++)
    {
        NSInteger bits = [self bitsOfVoice:v group:group];
        if (group == DeskOPLL && v == kOpllDrums) { mask ^= bits; continue; } // chaque percussion de son côté, comme sur son carré
        mask = (mask & bits) == bits ? mask & ~bits : mask | bits;
    }
    [self setMask:mask ofGroup:group];
}

#pragma mark Réglages

- (void)setVolume:(float)volume strip:(int)strip
{
    UInt32 bus = [self busOfStrip:strip];
    volume = volume < 0.0f ? 0.0f : volume > 1.0f ? 1.0f : volume;
    for (UInt32 last = bus + [self busesOfStrip:strip]; bus < last; bus++)
    {
        [[engine deskOutput] deskSetParameter:kMultiChannelMixerParam_Volume bus:bus value:volume];
        [[NSUserDefaults standardUserDefaults] setFloat:volume forKey:(bus < DESK_MONO ? [NSString stringWithFormat:@"vol-%u", (unsigned int)bus]
                                                                                                 : [NSString stringWithFormat:@"moonVol-%u", (unsigned int)(bus - DESK_MONO)])];
    }
}

- (void)setPan:(float)pan strip:(int)strip
{
    UInt32 bus = [self busOfStrip:strip];
    pan = pan < -1.0f ? -1.0f : pan > 1.0f ? 1.0f : pan;
    if (fabsf(pan) < 0.04f) pan = 0.0f; // le centre accroche
    if (bus >= DESK_MONO)
    {
        // MoonSound : une balance, qui laisse intacts les panoramiques inscrits dans le morceau
        opl4_balance[bus - DESK_MONO] = pan;
        [[NSUserDefaults standardUserDefaults] setFloat:pan forKey:[NSString stringWithFormat:@"moonPan-%u", (unsigned int)(bus - DESK_MONO)]];
        return;
    }
    for (UInt32 last = bus + [self busesOfStrip:strip]; bus < last; bus++)
    {
        [[engine deskOutput] deskSetParameter:kMultiChannelMixerParam_Pan bus:bus value:pan];
        [[NSUserDefaults standardUserDefaults] setFloat:pan forKey:[NSString stringWithFormat:@"pan-%u", (unsigned int)bus]];
    }
}

- (float)pitchOfSample:(const DeskFmState *)state
{
    if (state->sample <= 0 || state->ratio <= 0.0f) return 0.0f;
    const DeskTuning *t = &tunings[(state->sample - 1) % SAMPLES];
    int best = 0;
    for (int i = 1; i < GUESSES; i++) if (t->votes[i] > t->votes[best]) best = i;
    float hz = t->votes[best] >= 3 ? exp2f(t->base[best]) * state->ratio : 0.0f;
    return hz > 25.0f ? hz : 0.0f;
}

// Écoute deux voies à chaque passage, à tour de rôle
- (void)learnTunings
{
    long key = [engine deskSongKey];
    if (key != songKey)
    {
        songKey = key;
        memset(tunings, 0, sizeof(tunings));
    }

    int first = kGroups[DeskMoonWave].firstStrip, count = kGroups[DeskMoonWave].voices, scope = first - kGroups[DeskOPLL].firstStrip;
    for (int tries = 0, done = 0; tries < count && done < 2; tries++)
    {
        int voice = listenTo;
        listenTo = (listenTo + 1) % count;
        if (strips[first + voice].level[0] <= kFloorDb && strips[first + voice].level[1] <= kFloorDb) continue;

        // Seulement au milieu d'une note : même échantillon et même hauteur depuis quelques passages
        const DeskFmState *a = &fmLog[0][scope + voice];
        BOOL steady = a->sample > 0;
        for (int k = 1; k < WAVE_DELAY; k++)
        {
            const DeskFmState *b = &fmLog[k][scope + voice];
            if (b->sample != a->sample || fabsf(b->ratio - a->ratio) > a->ratio * 0.01f) steady = NO;
        }
        if (!steady) continue;

        done++;
        float hz = [engine deskMeasurePitchOfBus:(int)[self busOfStrip:first + voice]];
        if (hz <= 0.0f) continue;

        DeskTuning *t = &tunings[(a->sample - 1) % SAMPLES];
        float base = log2f(hz / a->ratio);
        int slot = -1, weakest = 0;
        for (int i = 0; i < GUESSES; i++)
        {
            if (t->votes[i] && fabsf(t->base[i] - base) < 0.5f / 12) slot = i;
            if (t->votes[i] < t->votes[weakest]) weakest = i;
        }
        if (slot >= 0)
        {
            t->base[slot] += (base - t->base[slot]) / (t->votes[slot] + 1);
            if (t->votes[slot] < 40) t->votes[slot]++;
            for (int i = 0; i < GUESSES; i++) if (i != slot && t->votes[i] > 0) t->votes[i]--; // les autres s'oublient
        }
        else { t->base[weakest] = base; t->votes[weakest] = 1; }
    }
}

// Relit tout dans le moteur : la table suit aussi ce qu'on règle dans les autres fenêtres
- (void)refresh
{
    CAOutputUnit *output = [engine deskOutput];
    [self refreshSolo];

    for (int g = 0; g < DeskGroupCount; g++)
    {
        if (kGroups[g].page != page) continue; // seul l'écran visible est suivi
        NSInteger mask = [self maskOfGroup:(DeskGroup)g];

        for (int v = 0; v < kGroups[g].voices; v++)
        {
            int strip = kGroups[g].firstStrip + v;
            DeskStrip *s = &strips[strip];
            UInt32 bus = (UInt32)[self busOfVoice:v group:(DeskGroup)g];
            BOOL moon = bus >= DESK_MONO;
            NSInteger bits = [self bitsOfVoice:v group:(DeskGroup)g];

            DeskStrip old = *s;
            s->volume  = [output deskParameter:kMultiChannelMixerParam_Volume bus:bus];
            s->pan     = moon ? opl4_balance[bus - DESK_MONO] : [output deskParameter:kMultiChannelMixerParam_Pan bus:bus];
            s->on      = (mask & bits) != bits;

            // Montée immédiate, puis chute : voir kFallDb et kHoldTime
            float levels[2];
            [engine deskLevels:levels ofBus:[self soundOfStrip:strip]];
            for (int b = 0; b < (moon ? 2 : 1); b++)
            {
                float db = gainToDb((s->silenced ? 0.0f : levels[b]) * s->volume * (moon ? kMoonScale : kFullScale));
                if (db > 0.0f) db = 0.0f;
                s->level[b] = fmaxf(fmaxf(db, s->level[b] - kFallDb / kFps), kFloorDb);
                if (db >= s->hold[b]) { s->hold[b] = db; s->holdTime[b] = (int)(kFps * kHoldTime); }
                else if (s->holdTime[b] > 0) s->holdTime[b]--;
                else s->hold[b] = fmaxf(s->hold[b] - kFallDb / kFps, kFloorDb);

                [meters[strip] showBar:b lit:(int)ceilf((s->level[b] - kFloorDb) / -kFloorDb * kSegments)
                                  hold:(s->hold[b] > kFloorDb ? (int)ceilf((s->hold[b] - kFloorDb) / -kFloorDb * kSegments) - 1 : -1)];
            }

            // Le reste de la tranche ne change que si un réglage a bougé
            if (old.volume != s->volume || old.pan != s->pan || old.on != s->on)
                [self setNeedsDisplayInRect:NSMakeRect([self xOfStrip:strip], kTop + kHeaderH, stripWidth(g), kViewH - kTop - kMargin - kHeaderH)];
        }
    }

    if (kGroups[DeskSCC].page == page)
    {
        int oldest = (waveTick + 1) % WAVE_DELAY;
        for (int v = 0; v < PSG_VOICES; v++)
        {
            const DeskStrip *s = &strips[kGroups[DeskPSG].firstStrip + v];
            [engine deskPsgState:&psgLog[waveTick][v] voice:v];
            BOOL quiet = !s->on || s->silenced;
            if (!psgLive) [squares[v] showState:&psgLog[oldest][v] dim:quiet];
            else
            {
                float tone, envelope;
                DeskFmState sound;
                memset(&sound, 0, sizeof(sound));
                sound.hz = psgHz(&psgLog[oldest][v], &tone, &envelope);
                [liveScopes[v] showBus:kGroups[DeskPSG].firstBus + v state:&sound engine:engine dim:quiet];
            }
        }
        for (int v = 0; v < SCC_VOICES; v++)
        {
            const DeskStrip *s = &strips[kGroups[DeskSCC].firstStrip + v];
            [engine deskSccState:&waveLog[waveTick][v] voice:v];
            BOOL quiet = !s->on || s->silenced;
            if (!sccLive) [waves[v] showState:&waveLog[oldest][v] dim:quiet];
            else
            {
                DeskFmState sound;
                memset(&sound, 0, sizeof(sound));
                sound.hz = sccHz(&waveLog[oldest][v]);
                [liveScopes[PSG_VOICES + v] showBus:kGroups[DeskSCC].firstBus + v state:&sound engine:engine dim:quiet];
            }
        }
        waveTick = oldest;
    }
    else
    {
        int oldest = (waveTick + 1) % WAVE_DELAY;
        for (int v = 0; v < SCOPES; v++)
        {
            int strip = kGroups[DeskOPLL].firstStrip + v, voice;
            DeskGroup g = [self groupOfStrip:strip voice:&voice];
            if (kGroups[g].page != page) continue;

            DeskFmState *now = &fmLog[waveTick][v];
            switch (g)
            {
                case DeskOPLL:   [engine deskOpllState:now voice:voice];   break;
                case DeskOPL:    [engine deskOplState:now voice:voice];    break;
                case DeskMoonFM: [engine deskMoonFmState:now voice:voice]; break;
                default:         [engine deskMoonWaveState:now voice:voice];
            }
            DeskFmState shown = fmLog[oldest][v];
            if (g == DeskMoonWave && !shown.patched) shown.hz = [self pitchOfSample:&shown];

            const DeskStrip *s = &strips[strip];
            [scopes[v] showBus:[self soundOfStrip:strip] state:&shown engine:engine dim:(!s->on || s->silenced)];
        }
        waveTick = oldest;
        if (page == kGroups[DeskMoonWave].page) [self learnTunings];
    }

    for (int p = 0; p < DeskPadSetCount; p++)
    {
        if (kPadSets[p].page != page) continue;
        NSInteger mask = [self maskOfGroup:kPadSets[p].group];

        for (int n = 0; n < kPadSets[p].count; n++)
        {
            int pad = kPadSets[p].first + n;
            float levels[2];
            [engine deskLevels:levels ofBus:kDrums[pad].bus];
            float db = gainToDb((bus_silenced[kDrums[pad].bus] ? 0.0f : levels[0]) * kFullScale);
            padLevel[pad] = fmaxf(fmaxf(db > 0.0f ? 0.0f : db, padLevel[pad] - 2.0f * kFallDb / kFps), kFloorDb);
            [lamps[pad] showGlow:padLevel[pad] <= -36.0f ? 0 : (int)ceilf((padLevel[pad] + 36.0f) / 36.0f * 8.0f)];

            BOOL on = !(mask >> [self bitOfPad:pad] & 1);
            if (on != padOn[pad])
            {
                padOn[pad] = on;
                [self setNeedsDisplayInRect:[self rectOfPad:pad]];
            }
        }
    }
}

// En pause, et tous les crête-mètres retombés
- (BOOL)isIdle
{
    if ([[engine deskOutput] isRunning]) return NO;
    for (int i = 0; i < DESK_STRIPS; i++)
        for (int b = 0; b < 2; b++)
            if (strips[i].level[b] > kFloorDb || strips[i].hold[b] > kFloorDb) return NO;
    for (int i = 0; i < DESK_PADS; i++)
        if (padLevel[i] > kFloorDb) return NO;
    return YES;
}

#pragma mark Souris

- (void)mouseDown:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    dragStrip = -1;
    dragPart = PartNone;

    if (anySolo() && NSPointInRect(p, [self clearSoloRect]))
    {
        [self clearSolo];
        [self refresh];
        return;
    }

    for (int t = 0; t < DeskPageCount; t++)
    {
        if (NSPointInRect(p, [self rectOfTab:t]))
        {
            dragTab = t;
            if (t != (int)page) [(mixingDesk *)[[self window] windowController] selectPage:t];
            return;
        }
    }

    for (int s = 0; s < DeskPadSetCount; s++)
    {
        if (kPadSets[s].page != page) continue;
        BOOL hit = NSPointInRect(p, [self invertRectOfPadSet:s]);
        if (hit) [self invertPadSet:s];
        for (int i = kPadSets[s].first; i < kPadSets[s].first + kPadSets[s].count && !hit; i++)
            if ((hit = NSPointInRect(p, [self rectOfPad:i]))) [self togglePad:i];
        if (hit) { [self refresh]; return; }
    }

    for (int g = 0; g < DeskGroupCount; g++)
    {
        if (kGroups[g].page == page && NSPointInRect(p, [self invertRectOfGroup:g]))
        {
            [self invertGroup:(DeskGroup)g];
            [self refresh];
            return;
        }
    }

    for (int i = 0; i < DESK_STRIPS; i++)
    {
        DeskGroup g = [self groupOfStrip:i voice:NULL];
        if (kGroups[g].page != page) continue;

        if (NSPointInRect(p, [self rectOfPart:PartOn strip:i]))
            [self toggleVoice:i];
        else if (NSPointInRect(p, [self rectOfPart:PartSolo strip:i]))
            [self toggleSolo:i];
        else if (g <= DeskSCC && NSPointInRect(p, [self rectOfPart:PartWave strip:i]))
            [self toggleWaveOfGroup:g];
        else if (NSPointInRect(p, [self rectOfPart:PartPan strip:i]))
        {
            if ([event clickCount] == 2) [self setPan:0.0f strip:i];
            else { dragStrip = i; dragPart = PartPan; dragFrom = p; dragValue = strips[i].pan; }
        }
        else if (NSPointInRect(p, [self rectOfPart:PartFader strip:i]))
        {
            if ([event clickCount] == 2) [self setVolume:1.0f strip:i];
            else { dragStrip = i; dragPart = PartFader; dragFrom = p; dragValue = gainToTravel(strips[i].volume); }
        }
        else continue;

        [self refresh];
        return;
    }
}

// Position de la souris sur l'écran
- (NSPoint)screenPointOf:(NSEvent *)event
{
#ifdef __APPLE__
    return [NSEvent mouseLocation];
#else
    return [[self window] convertBaseToScreen:[event locationInWindow]];
#endif
}

// Un onglet tiré hors de sa rangée devient une fenêtre, qui suit la souris jusqu'au relâchement
- (void)dragTabTo:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil], screen = [self screenPointOf:event];

    if (alone)
    {
        [(mixingDesk *)[[self window] windowController] followMouse:screen];
        return;
    }
    if (!floating)
    {
        BOOL outside = p.y > kTop + 40 || p.y < -40 || p.x < -25 || p.x > [self bounds].size.width + 25;
        if (outside) floating = [(mixingDesk *)[[self window] windowController] detachPage:(DeskPage)dragTab];
    }
    [floating followMouse:screen];
}

- (void)mouseDragged:(NSEvent *)event
{
    if (dragTab >= 0)
    {
        [self dragTabTo:event];
        return;
    }
    if (dragStrip < 0) return;

    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    float up = (float)(dragFrom.y - p.y), right = (float)(p.x - dragFrom.x);

    if (dragPart == PartPan)
        [self setPan:dragValue + (right + up) / 80.0f strip:dragStrip];
    else if (dragPart == PartFader)
    {
        float travel = dragValue + up / (float)kFaderH;
        travel = travel < 0.0f ? 0.0f : travel > 1.0f ? 1.0f : travel;
        [self setVolume:travelToGain(travel) strip:dragStrip];
    }
    [self refresh];
}

- (void)mouseUp:(NSEvent *)event
{
    if (dragTab >= 0)
    {
        dragTab = -1;
        floating = nil;
        if (alone) [(mixingDesk *)[[self window] windowController] dockIfOverMain:[self screenPointOf:event]];
        return;
    }
    dragStrip = -1;
    dragPart = PartNone;
}

#pragma mark Dessin

- (void)drawText:(NSString *)text center:(NSPoint)center size:(CGFloat)size bold:(BOOL)bold color:(NSColor *)color
{
    NSFont *font = bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size];
    NSDictionary *style = [NSDictionary dictionaryWithObjectsAndKeys:font, NSFontAttributeName, color, NSForegroundColorAttributeName, nil];
    NSSize s = [text sizeWithAttributes:style];
    [text drawAtPoint:NSMakePoint(round(center.x - s.width / 2), round(center.y - s.height / 2)) withAttributes:style];
}

// Titre de panneau, aligné à gauche
- (void)drawText:(NSString *)text x:(CGFloat)x y:(CGFloat)y size:(CGFloat)size
{
    NSDictionary *style = [NSDictionary dictionaryWithObjectsAndKeys:[NSFont boldSystemFontOfSize:size], NSFontAttributeName,
                           rgb(0xf2f4f7, 1), NSForegroundColorAttributeName, nil];
    [text drawAtPoint:NSMakePoint(x, round(y - [text sizeWithAttributes:style].height / 2)) withAttributes:style];
}

- (void)fillRound:(NSRect)rect radius:(CGFloat)radius color:(NSColor *)color
{
    [color set];
    [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] fill];
}

- (void)drawButton:(NSRect)rect title:(NSString *)title lit:(BOOL)lit color:(int)color size:(CGFloat)size
{
    [self fillRound:rect radius:4 color:rgb(0x0d0f12, 1)];
    [self fillRound:NSInsetRect(rect, 1, 1) radius:3 color:lit ? rgb(color, 1) : rgb(0x31363e, 1)];
    [self drawText:title center:NSMakePoint(NSMidX(rect), NSMidY(rect)) size:size bold:YES
             color:lit ? rgb(0x101214, 1) : rgb(0xa9b0ba, 1)];
}

- (void)drawPan:(int)strip
{
    DeskStrip *s = &strips[strip];
    NSRect r = [self rectOfPart:PartPan strip:strip];
    NSPoint c = NSMakePoint(NSMidX(r), NSMidY(r));
    double angle = s->pan * 135.0 * M_PI / 180.0;

    // Arc éclairé, du centre vers la position
    NSBezierPath *ring = [NSBezierPath bezierPath];
    for (int i = 0; i <= 24; i++)
    {
        double a = angle * i / 24.0;
        NSPoint q = NSMakePoint(c.x + sin(a) * 18, c.y - cos(a) * 18);
        if (i == 0) [ring moveToPoint:q]; else [ring lineToPoint:q];
    }
    [ring setLineWidth:3];
    [rgb(0x4fb7ff, 1) set];
    if (s->pan != 0.0f) [ring stroke];

    [rgb(0x0d0f12, 1) set];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(c.x - 15, c.y - 15, 30, 30)] fill];
    [rgb(0x454c57, 1) set];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(c.x - 13.5, c.y - 13.5, 27, 27)] fill];

    NSBezierPath *mark = [NSBezierPath bezierPath];
    [mark moveToPoint:NSMakePoint(c.x + sin(angle) * 4, c.y - cos(angle) * 4)];
    [mark lineToPoint:NSMakePoint(c.x + sin(angle) * 12, c.y - cos(angle) * 12)];
    [mark setLineWidth:2.5];
    [rgb(0xf2f4f7, 1) set];
    [mark stroke];

    int percent = (int)lroundf(fabsf(s->pan) * 100.0f);
    NSString *text = percent == 0 ? L(@"C|pan") : [NSString stringWithFormat:(s->pan < 0 ? L(@"L%d") : L(@"R%d")), percent];
    [self drawText:text center:NSMakePoint(c.x, c.y + 27) size:10 bold:NO color:rgb(0xc3c9d2, 1)];
}

- (void)drawFader:(int)strip
{
    DeskStrip *s = &strips[strip];
    CGFloat cx = [self faderCenterOfStrip:strip];
    static const float marks[] = { 0, -6, -12, -24, -48 };

    for (int i = 0; i < 5; i++)
    {
        CGFloat y = round(kFaderY + kFaderH * (1.0 - gainToTravel(powf(10.0f, marks[i] / 20.0f))));
        [rgb(0x5a626e, 1) set];
        NSRectFill(NSMakeRect(cx - 11, y, 22, 1));
    }
    [self fillRound:NSMakeRect(cx - 2.5, kFaderY - 4, 5, kFaderH + 8) radius:2 color:rgb(0x0d0f12, 1)];

    CGFloat y = kFaderY + kFaderH * (1.0 - gainToTravel(s->volume));
    [self fillRound:NSMakeRect(cx - 13, y - 9, 26, 19) radius:3 color:rgb(0x0d0f12, 1)];
    [self fillRound:NSMakeRect(cx - 12, y - 8, 24, 16) radius:2.5 color:rgb(s->on && !s->silenced ? 0xd6dae0 : 0x7b838e, 1)];
    [rgb(0x15181c, 1) set];
    NSRectFill(NSMakeRect(cx - 12, y - 0.75, 24, 1.5));

    float db = gainToDb(s->volume);
    NSString *text = db < -99.0f ? L(@"off|volume") : [NSString stringWithFormat:@"%.1f dB", db > -0.05f ? 0.0f : db];
    [self drawText:text center:NSMakePoint([self xOfStrip:strip] + [self widthOfStrip:strip] / 2, kValueY + 12) size:10 bold:NO color:rgb(0xc3c9d2, 1)];
}

- (void)drawPadSet:(DeskPadSet)set
{
    const DeskPadSetInfo *s = &kPadSets[set];
    NSRect r = [self rectOfPadSet:set];
    [self fillRound:r radius:8 color:rgb(0x23272d, 1)];
    [self drawText:L(s->title) x:r.origin.x + 13 y:r.origin.y + 19 size:13];
    [self drawButton:[self invertRectOfPadSet:set] title:L(@"INVERT") lit:NO color:0 size:10];

    for (int n = 0; n < s->count; n++)
    {
        NSRect pad = [self rectOfPad:s->first + n];
        BOOL on = padOn[s->first + n];
        [self fillRound:pad radius:7 color:rgb(0x0d0f12, 1)];
        [self fillRound:NSInsetRect(pad, 1, 1) radius:6 color:on ? rgb(0x3ddc84, 1) : rgb(0x31363e, 1)];
        [self drawText:kDrums[s->first + n].name
                center:NSMakePoint(NSMidX(pad), NSMidY(pad) - 6) size:s->fontSize bold:YES
                 color:on ? rgb(0x101214, 1) : rgb(0xa9b0ba, 1)];
    }
}

- (void)drawRect:(NSRect)dirty
{
    [rgb(0x15181c, 1) set];
    NSRectFill([self bounds]);

    for (int t = 0; t < DeskPageCount; t++)
        if ([self hasTab:t]) [self drawButton:[self rectOfTab:t] title:L(kPageNames[t]) lit:t == (int)page color:0xd6dae0 size:11];
    if (anySolo()) [self drawButton:[self clearSoloRect] title:L(@"CLEAR SOLO") lit:YES color:0xffc83d size:9];

    for (int p = 0; p < DeskPadSetCount; p++)
        if (kPadSets[p].page == page) [self drawPadSet:(DeskPadSet)p];

    for (int g = 0; g < DeskGroupCount; g++)
    {
        if (kGroups[g].page != page) continue;
        NSRect r = [self rectOfGroup:g];
        [self fillRound:r radius:8 color:rgb(0x23272d, 1)];
        [self drawText:L([NSString stringWithUTF8String:kGroups[g].title]) x:r.origin.x + 13 y:r.origin.y + 19 size:14];
        [self drawButton:[self invertRectOfGroup:g] title:L(@"INVERT") lit:NO color:0 size:10];
    }

    for (int i = 0; i < DESK_STRIPS; i++)
    {
        int voice;
        DeskGroup g = [self groupOfStrip:i voice:&voice];
        if (kGroups[g].page != page) continue;
        CGFloat x = [self xOfStrip:i], w = stripWidth(g);
        if (!NSIntersectsRect(dirty, NSMakeRect(x, 0, w, kViewH))) continue;

        if (voice > 0)
        {
            [rgb(0x15181c, 1) set];
            NSRectFill(NSMakeRect(x, kTop + kHeaderH + 2, 1, kViewH - kTop - kMargin - kHeaderH - 10));
        }
        NSString *name = g == DeskOPL && voice == kOplAdpcm ? @"ADPCM" : [self isDrums:i] ? @"DRUM" : [NSString stringWithFormat:@"%s%d", kGroups[g].name, voice];
        [self drawText:name
                center:NSMakePoint(x + w / 2, kTop + kHeaderH + 12) size:11 bold:YES
                 color:strips[i].on && !strips[i].silenced ? rgb(0xf2f4f7, 1) : rgb(0x8d95a0, 1)];
        [self drawButton:[self rectOfPart:PartOn strip:i] title:(strips[i].on ? L(@"ON") : L(@"MUTE")) lit:strips[i].on color:0x3ddc84 size:(kGroups[g].narrow ? 10 : 11)];
        [self drawButton:[self rectOfPart:PartSolo strip:i] title:L(@"SOLO") lit:strips[i].solo color:0xffc83d size:9];
        [self drawPan:i];
        [self drawFader:i];
    }
}

@end

// ---------------------------------------------------------------------------
@interface mixingDesk ()
- (id)initWithEngine:(kssObject *)engine alone:(int)onlyPage;
- (void)toggle:(id)sender;
+ (mixingDesk *)deskOfPage:(DeskPage)page;
- (void)redrawTabs;
- (void)scheduleRefresh;
- (void)fitWindowToPage:(DeskPage)page;
@end

static mixingDesk *sharedDesk = nil;
static mixingDesk *otherDesks[DeskPageCount]; // une fenêtre par écran détaché, gardée une fois créée
static kssObject  *deskEngine = nil;

static void saveDetached(void)
{
    int bits = 0;
    for (int p = 0; p < DeskPageCount; p++) if (detachedPage[p]) bits |= 1 << p;
    [[NSUserDefaults standardUserDefaults] setInteger:bits forKey:@"mixingDeskDetached"];
}

// Le nom sous lequel macOS garde la place d'une fenêtre. -1 : la principale
static NSString *nameOfDesk(int page) { return page < 0 ? @"mixingDesk" : [NSString stringWithFormat:@"mixingDesk-%d", page]; }

@implementation mixingDesk

+ (void)installWithEngine:(kssObject *)engine
{
    if (sharedDesk) return;
    deskEngine = engine;

    // Les écrans détachés la dernière fois ; il en reste toujours un dans la fenêtre principale
    NSInteger bits = [[NSUserDefaults standardUserDefaults] integerForKey:@"mixingDeskDetached"];
    if ((bits & ((1 << DeskPageCount) - 1)) == (1 << DeskPageCount) - 1) bits = 0;
    for (int p = 0; p < DeskPageCount; p++) detachedPage[p] = bits >> p & 1;

    sharedDesk = [[mixingDesk alloc] initWithEngine:engine alone:-1];

    // CAOutputUnit remet le bus 0 à fond après avoir relu les réglages : on rend à PSG0 son volume
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults objectForKey:@"vol-0"])
        [[engine deskOutput] deskSetParameter:kMultiChannelMixerParam_Volume bus:0 value:[defaults floatForKey:@"vol-0"]];

    // Un bruit coupé seul, du temps du bouton NOISE, resterait muet sans que rien ne le montre
    NSInteger psgMask = [defaults integerForKey:@"psgMask"], cleaned = psgMask;
    for (int v = 0; v < 3; v++) if (!(psgMask >> v & 1)) cleaned &= ~(8 << v);
    if (cleaned != psgMask)
    {
        [engine setPsgMask:cleaned];
        [defaults setInteger:cleaned forKey:@"psgMask"];
    }

    // MoonSound : mainMenu.m ne connaît pas ces réglages, on les rend ici
    [engine setOpl4FmMask:[defaults integerForKey:@"opl4FmMask"]];
    [engine setOpl4WaveMask:[defaults integerForKey:@"opl4WaveMask"]];
    for (int v = 0; v < DESK_MOON; v++)
        opl4_balance[v] = [defaults floatForKey:[NSString stringWithFormat:@"moonPan-%d", v]];

    // Le menu principal n'est pas toujours prêt pendant awakeFromNib
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMenu *menu = [NSApp windowsMenu];
        if (menu == nil) menu = [[[NSApp mainMenu] itemAtIndex:0] submenu]; // pas de menu Fenêtre : celui de l'application

        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:L(@"Mixing Desk") action:@selector(toggle:) keyEquivalent:@"2"];
        // [item setKeyEquivalentModifierMask:NSEventModifierFlagCommand | NSEventModifierFlagControl];
        [item setTarget:sharedDesk];
        [menu insertItem:item atIndex:3];
    });
}

+ (void)toggleDesk
{
    if (sharedDesk == nil)
    {
        NSBeep(); // installWithEngine: n'a pas été appelé
        return;
    }
    [sharedDesk toggle:nil];
}

+ (void)reopen:(NSArray *)names
{
    for (int p = 0; p < DeskPageCount; p++)
        if (detachedPage[p] && [names containsObject:nameOfDesk(p)]) [[mixingDesk deskOfPage:(DeskPage)p] showWindow:nil];
    if (!sharedDesk || ![names containsObject:nameOfDesk(-1)]) return;
    [sharedDesk showWindow:nil];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"mixingDeskOpened" object:sharedDesk]; // pour le bouton MIXER du lecteur
}

+ (BOOL)deskIsOpen
{
    return sharedDesk && [[sharedDesk window] isVisible];
}

+ (BOOL)mixWave:(signed char *)points count:(int)count
{
    return deskEngine ? [deskEngine deskMixWave:points count:count] : NO;
}

// onlyPage : l'écran d'une fenêtre détachée, ou -1 pour la fenêtre principale
- (id)initWithEngine:(kssObject *)engine alone:(int)onlyPage
{
    NSInteger page = onlyPage;
    if (onlyPage < 0)
    {
        page = [[NSUserDefaults standardUserDefaults] integerForKey:@"mixingDeskPage"];
        if (page < 0 || page >= DeskPageCount) page = 0;
        while (detachedPage[page]) page = (page + 1) % DeskPageCount;
    }

    NSSize size = [mixingDeskView sizeOfPage:(DeskPage)page];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(200, 200, size.width, size.height)
                                                   styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
                                                     backing:NSBackingStoreBuffered
                                                       defer:YES];
    self = [super initWithWindow:window];
    if (self)
    {
        [self setShouldCascadeWindows:NO]; // sinon macOS la décale à l'ouverture, et oublie sa place
        deskView = [[mixingDeskView alloc] initWithEngine:engine page:(DeskPage)page alone:(onlyPage >= 0)];
        [window setTitle:(onlyPage >= 0 ? [NSString stringWithFormat:L(@"Mixing Desk - %@"), L(kPageNames[page])] : L(@"Mixing Desk"))];
#ifdef __APPLE__
        [window setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]];
#endif
        [window setReleasedWhenClosed:NO];
        [window setContentView:deskView];
        [window setDelegate:self];
        [window center];
        [window setFrameAutosaveName:nameOfDesk(onlyPage)];
        [self fitWindowToPage:(DeskPage)page]; // la position est retrouvée, la taille dépend de l'écran
    }
    return self;
}

// Taille de l'écran choisi, en gardant fixe le coin en haut à gauche (donc les onglets)
- (void)fitWindowToPage:(DeskPage)page
{
    NSWindow *window = [self window];
    NSSize size = [mixingDeskView sizeOfPage:page];
    NSRect old = [window frame];
    NSRect frame = [window frameRectForContentRect:NSMakeRect(0, 0, size.width, size.height)];
    frame.origin = NSMakePoint(old.origin.x, NSMaxY(old) - frame.size.height);
    [window setFrame:frame display:YES];
}

- (void)selectPage:(int)page
{
    [[NSUserDefaults standardUserDefaults] setInteger:page forKey:@"mixingDeskPage"];
    [deskView showPage:(DeskPage)page];
    [self fitWindowToPage:(DeskPage)page];
    [deskView refresh];
}

- (void)toggle:(id)sender
{
    if ([[self window] isVisible])
    {
        // Les fenêtres détachées se cachent aussi, mais restent détachées pour la prochaine ouverture.
        // La principale se ferme en dernier : c'est elle qui coupe les solos quand il ne reste rien.
        for (int p = 0; p < DeskPageCount; p++) [[otherDesks[p] window] orderOut:nil];
        [[self window] close];
        return;
    }
    // Les écrans détachés reviennent là où on les avait laissés
    for (int p = 0; p < DeskPageCount; p++)
        if (detachedPage[p]) [[mixingDesk deskOfPage:(DeskPage)p] showWindow:sender];
    [self showWindow:sender];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"mixingDeskOpened" object:self]; // pour le bouton MIXER du lecteur
}

+ (mixingDesk *)deskOfPage:(DeskPage)page
{
    if (!otherDesks[page]) otherDesks[page] = [[mixingDesk alloc] initWithEngine:deskEngine alone:page];
    return otherDesks[page];
}

- (void)redrawTabs
{
    [deskView setNeedsDisplay:YES];
}

// Sort un écran de la fenêtre principale. Renvoie nil si c'est le dernier.
- (mixingDesk *)detachPage:(DeskPage)page
{
    int next = -1;
    for (int k = 1; k < DeskPageCount && next < 0; k++)
        if (!detachedPage[(page + k) % DeskPageCount]) next = (page + k) % DeskPageCount;
    if (next < 0) return nil;

    detachedPage[page] = YES;
    saveDetached();
    if ([deskView page] == page) [self selectPage:next];
    [self redrawTabs];

    mixingDesk *desk = [mixingDesk deskOfPage:page];
    [desk showWindow:self];
    return desk;
}

// Garde l'onglet de la fenêtre sous la souris
- (void)followMouse:(NSPoint)screen
{
    NSWindow *window = [self window];
    NSRect frame = [window frame];
    CGFloat titleBar = frame.size.height - kViewH;
    [window setFrameOrigin:NSMakePoint(screen.x - kMargin - 46, screen.y + titleBar + 26 - frame.size.height)];
}

// Lâchée sur la rangée d'onglets de la fenêtre principale, une fenêtre détachée y reprend sa place
- (BOOL)dockIfOverMain:(NSPoint)screen
{
    NSWindow *main = [sharedDesk window];
    if (self == sharedDesk || ![main isVisible]) return NO;
    NSRect target = [main frame];
    CGFloat height = target.size.height - kViewH + kTop;
    target.origin.y += target.size.height - height;
    target.size.height = height;
    if (!NSPointInRect(screen, target)) return NO;

    int page = [deskView page];
    [[self window] close];
    [sharedDesk selectPage:page];
    return YES;
}

// Le rafraîchissement ne tourne que lorsque la fenêtre est ouverte
- (void)showWindow:(id)sender
{
    [super showWindow:sender];
    if (refreshTimer) return;
    [deskView refresh];
    [self scheduleRefresh];
}

// 30 fois par seconde pendant la lecture. En pause, ou si la fenêtre est cachée, 4 fois suffisent :
// juste de quoi voir la lecture reprendre et suivre les réglages faits dans les autres fenêtres.
- (void)scheduleRefresh
{
    BOOL slow = [deskView isIdle];
#ifdef __APPLE__
    if (!([[self window] occlusionState] & NSWindowOcclusionStateVisible)) slow = YES;
#endif
    refreshTimer = [NSTimer timerWithTimeInterval:(slow ? 0.25 : 1.0 / kFps) target:self selector:@selector(tick:) userInfo:nil repeats:NO];
#ifdef __APPLE__
    [refreshTimer setTolerance:(slow ? 0.1 : 0.004)];
#endif
    [[NSRunLoop mainRunLoop] addTimer:refreshTimer forMode:NSRunLoopCommonModes];
}

- (void)tick:(NSTimer *)timer
{
    [deskView refresh];
    [self scheduleRefresh];
}

- (void)windowWillClose:(NSNotification *)notification
{
    [refreshTimer invalidate];
    refreshTimer = nil;

    // Fermer une fenêtre détachée remet son onglet dans la fenêtre principale
    if ([deskView alone])
    {
        detachedPage[[deskView page]] = NO;
        saveDetached();
        [sharedDesk redrawTabs];
    }

    // Plus aucune fenêtre : sans cela, KSS-X resterait presque muet sans que rien ne l'explique
    BOOL open = self != sharedDesk && [[sharedDesk window] isVisible];
    for (int p = 0; p < DeskPageCount; p++)
        if (otherDesks[p] != self && [[otherDesks[p] window] isVisible]) open = YES;
    if (!open) [deskView clearSolo];
}

@end
