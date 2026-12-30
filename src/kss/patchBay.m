#import "patchBay.h"
#import "darkAlert.h"
#import "kssmidi.h"
#import "midiNames.h"
#import "KSSArchive.h"
#import "localized.h"
#import <AudioToolbox/AudioToolbox.h>
#include <math.h>

// ---------------------------------------------------------------------------
// Les pistes, dans l'ordre de kssroute.h. Les noms sont ceux de la table de mixage.
// ---------------------------------------------------------------------------
enum { BankPSG, BankSCC, BankOPLL, BankOPL, BankMoon, BankWave, BankMidi, BankCount };

typedef struct {
    const char *title, *name, *longName;
    int first, count, color;
    CGFloat x, y, w, h;             // le panneau
    int columns;
    CGFloat tileW, tileH, stepX, stepY;
} Bank;

static const CGFloat kViewW = 1206;
static const CGFloat kSideX = 904, kSideY = 50, kSideW = 288; // les réglages

static const Bank kBanks[BankCount] = {
    { "PSG",            "PSG",  "PSG",     ROUTE_PSG,  3,  0x3ddc84, 14,  50,  302, 88,  9,  88, 52, 97, 60 },
    { "SCC",            "SCC",  "SCC",     ROUTE_SCC,  5,  0x4fb7ff, 324, 50,  568, 88,  9,  88, 52, 97, 60 },
    { "OPLL",           "OPLL", "OPLL",    ROUTE_OPLL, 9,  0xffc83d, 14,  146, 878, 88,  9,  88, 52, 97, 60 },
    { "OPL",            "OPL",  "OPL",     ROUTE_OPL,  9,  0xff7a59, 14,  242, 878, 88,  9,  88, 52, 97, 60 },
    { "MOONSOUND FM",   "FM",   "Moon FM", ROUTE_MOON, 18, 0xb48cff, 14,  338, 878, 148, 9,  88, 52, 97, 60 },
    { "MOONSOUND WAVE", "W",    "Moon W",  ROUTE_WAVE, 24, 0xff6fb5, 14,  494, 878, 110, 12, 64, 34, 72.7, 40 },
    { "MIDI",           "MIDI", "MIDI",    ROUTE_MIDI, ROUTE_MIDIS, 0x5fe0d0, 14, 612, 878, 70, 8, 102, 34, 109.6, 40 }, // plus haut s'il y a deux rangées
};

// Les appareils MIDI que l'utilisateur a ajoutés. Leur place dans kssroute.h ne change pas quand on en retire un autre.
typedef struct {
    BOOL used;
    int  identifier;            // celui de macOS, 0 : le port virtuel de KSS-X
    NSString *name;
    int  channel, program, volume; // 1-16, 0-128 (0 : celui de l'appareil), 0-127
    int  bank;                  // MSB * 128 + LSB, -1 : aucune
    BOOL following;             // ce qu'on a dit à kssmidi.m
    ROUTE_MIDI_SOUND own[16];   // SUIVRE : le son choisi pour chaque instrument de l'OPLL. program 0 : celui qui lui ressemble
    NSString *table;            // les noms de ses sons, voir midiNames.h. nil : General MIDI
} Midi;
static Midi midis[ROUTE_MIDIS];

static int midiCount(void)
{
    int count = 0;
    for (int i = 0; i < ROUTE_MIDIS; i++) if (midis[i].used) count++;
    return count;
}

// Le panneau MIDI prend une deuxième rangée au-delà de sept appareils, et la fenêtre avec lui
static CGFloat midiHeight(void) { return midiCount() >= 8 ? 110 : 70; }
static CGFloat viewHeight(void) { return 612 + midiHeight() + 40; }
static CGFloat sideHeight(void) { return 612 + midiHeight() - kSideY; }

// Les percussions de l'OPLL et le bruit du PSG : cinq percussions sur un seul câble, en départ seulement
static BOOL isDrums(int track) { return track == ROUTE_RHYTHM || track == ROUTE_NOISE; }

static int bankOf(int track)
{
    if (track == ROUTE_RHYTHM) return BankOPLL;
    if (track == ROUTE_NOISE) return BankPSG;
    int bank = 0;
    while (bank < BankCount - 1 && track >= kBanks[bank + 1].first) bank++;
    return bank;
}

static int colorOf(int track) { return kBanks[bankOf(track)].color; }

static NSString *nameOf(int track)
{
    if (isDrums(track)) return @"DRUM"; // entre deux prises, il n'y a pas la place d'un mot
    if (track >= ROUTE_MIDI) return midis[track - ROUTE_MIDI].name;
    const Bank *bank = &kBanks[bankOf(track)];
    return [NSString stringWithFormat:@"%s%d", bank->name, track - bank->first];
}

// Dans une phrase, « FM3 » ne dit pas de quelle puce il s'agit
static NSString *longNameOf(int track)
{
    if (track == ROUTE_RHYTHM) return L(@"OPLL Rhythm");
    if (track == ROUTE_NOISE) return L(@"PSG Noise");
    if (track >= ROUTE_MIDI) return [NSString stringWithFormat:@"%@ (%d)", midis[track - ROUTE_MIDI].name, midis[track - ROUTE_MIDI].channel];
    const Bank *bank = &kBanks[bankOf(track)];
    return [NSString stringWithFormat:@"%s%d", bank->longName, track - bank->first];
}

// Un appareil MIDI n'existe que si on l'a ajouté
static BOOL exists(int track) { return track < ROUTE_MIDI || isDrums(track) || midis[track - ROUTE_MIDI].used; }

// Rien ne sort d'un appareil MIDI, rien n'entre dans une rythmique
static BOOL canSend(int track) { return track < ROUTE_MIDI || isDrums(track); }
static BOOL canReceive(int track) { return !isDrums(track); }

// La vue est retournée : y descend
static NSRect placeRect(const Bank *bank, int place)
{
    return NSMakeRect(bank->x + 7 + (place % bank->columns) * bank->stepX, bank->y + 28 + (place / bank->columns) * bank->stepY,
                      bank->tileW, bank->tileH);
}

static const CGFloat kNoiseW = 232; // à côté du titre, qui est court

static NSRect tileRect(int track)
{
    const Bank *bank = &kBanks[bankOf(track)];
    int place = track - bank->first;
    // Au-dessus des voies 6 à 8 : ce sont elles que la rythmique occupe
    if (track == ROUTE_RHYTHM) return NSMakeRect(bank->x + 7 + 6 * bank->stepX, bank->y + 4, 2 * bank->stepX + bank->tileW, 20);
    if (track == ROUTE_NOISE) return NSMakeRect(bank->x + 7 + 2 * bank->stepX + bank->tileW - kNoiseW, bank->y + 4, kNoiseW, 20);
    if (track >= ROUTE_MIDI)
    {
        // À la suite, sans trous
        if (!midis[place].used) return NSMakeRect(-1000, -1000, 0, 0);
        for (int i = place - 1; i >= 0; i--) if (!midis[i].used) place--;
    }
    return placeRect(bank, place);
}

// La tuile « + », après la dernière. Vide quand tout est pris
static NSRect plusRect(void)
{
    int count = midiCount();
    return count < ROUTE_MIDIS ? placeRect(&kBanks[BankMidi], count) : NSMakeRect(-1000, -1000, 0, 0);
}

// Les tuiles de la MoonSound Wave sont plus petites : une prise à chaque bout
static NSPoint inputOf(int track)
{
    NSRect r = tileRect(track);
    return track >= ROUTE_WAVE ? NSMakePoint(NSMinX(r) + 11, NSMinY(r) + 15) : NSMakePoint(NSMinX(r) + 14, NSMaxY(r) - 14);
}

static NSPoint outputOf(int track)
{
    NSRect r = tileRect(track);
    if (isDrums(track)) return NSMakePoint(NSMaxX(r) - 14, NSMidY(r));
    return track >= ROUTE_WAVE ? NSMakePoint(NSMaxX(r) - 11, NSMinY(r) + 15) : NSMakePoint(NSMaxX(r) - 14, NSMaxY(r) - 14);
}

// ---------------------------------------------------------------------------
// Couleurs et outils, comme la table de mixage
// ---------------------------------------------------------------------------
static NSColor *rgb(int hex, CGFloat alpha)
{
    return [NSColor colorWithCalibratedRed:((hex >> 16) & 255) / 255.0
                                     green:((hex >> 8) & 255) / 255.0
                                      blue:(hex & 255) / 255.0 alpha:alpha];
}

static void fillRound(NSRect rect, CGFloat radius, NSColor *color)
{
    [color set];
    [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] fill];
}

static void fillCircle(NSPoint center, CGFloat radius, NSColor *color)
{
    [color set];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(center.x - radius, center.y - radius, radius * 2, radius * 2)] fill];
}

static NSDictionary *textStyle(CGFloat size, BOOL bold, NSColor *color)
{
    return [NSDictionary dictionaryWithObjectsAndKeys:
            bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size], NSFontAttributeName,
            color, NSForegroundColorAttributeName, nil];
}

// side : 0 à gauche de x, 0.5 centré, 1 à droite
static void drawText(NSString *text, CGFloat x, CGFloat y, CGFloat side, CGFloat size, BOOL bold, NSColor *color)
{
    NSDictionary *style = textStyle(size, bold, color);
    NSSize s = [text sizeWithAttributes:style];
    [text drawAtPoint:NSMakePoint(round(x - s.width * side), round(y - s.height / 2)) withAttributes:style];
}

// Un nom trop long pour sa place finit par des points de suspension
static NSString *shorten(NSString *text, CGFloat size, CGFloat width)
{
    NSDictionary *style = textStyle(size, YES, rgb(0, 1));
    if ([text sizeWithAttributes:style].width <= width) return text;
    while ([text length] > 2 && [[text stringByAppendingString:@"\u2026"] sizeWithAttributes:style].width > width)
        text = [text substringToIndex:[text length] - 1];
    return [text stringByAppendingString:@"\u2026"];
}

// Une phrase entière, centrée, sur autant de lignes qu'il faut
static void drawParagraph(NSString *text, NSRect rect)
{
    NSMutableParagraphStyle *lines = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [lines setAlignment:NSTextAlignmentCenter];
    [lines setLineSpacing:4];
    NSMutableDictionary *style = [NSMutableDictionary dictionaryWithDictionary:textStyle(12, NO, rgb(0x8d95a0, 1))];
    [style setObject:lines forKey:NSParagraphStyleAttributeName];
    [text drawInRect:rect withAttributes:style];
}

static void drawButton(NSString *title, NSRect rect, int face, int text)
{
    fillRound(rect, 5, rgb(0x0d0f12, 1));
    fillRound(NSInsetRect(rect, 1, 1), 4, rgb(face, 1));
    drawText(title, NSMidX(rect), NSMidY(rect), 0.5, 10, YES, rgb(text, 1));
}

// ---------------------------------------------------------------------------
// Les câbles et les sons : partagés avec le moteur, l'export et le glisser
// ---------------------------------------------------------------------------
enum { kWaves = ROUTE_MIDI - ROUTE_WAVE };
static BOOL isWave(int track) { return track >= ROUTE_WAVE && track < ROUTE_MIDI; }

static ROUTES setup;                          // setup.to : la piste d'arrivée de chaque câble, ou -1
static unsigned char instruments[ROUTE_TRACKS]; // FM : 1 à 15, ou 0 pour un son retouché
static NSString *samplePaths[kWaves];
static NSString *zipPlaces[kWaves];          // d'où il vient, s'il vient d'un zip : /Musique/Samples.zip/Morceau/01.wav
static BOOL bypassed;
static kssObject *bayEngine;
static patchBay *sharedBay;

static int sourceOf(int track)
{
    for (int i = 0; i < ROUTE_TRACKS; i++) if (setup.to[i] == track) return i;
    return -1;
}

static int targetOf(int track) { return setup.to[track]; }

// Un appareil MIDI débranché : la piste qu'on y envoyait garde son propre son
static BOOL isMissing(int track) { return track >= ROUTE_MIDI && track < ROUTE_RHYTHM && ![kssMidi isPresent:track - ROUTE_MIDI]; }

static BOOL isFm(int track) { return track >= ROUTE_OPLL && track < ROUTE_WAVE; }

// Peut-elle prendre l'instrument d'une piste FM ?
static BOOL canFollow(int track) { return track >= ROUTE_OPLL && track < ROUTE_MIDI; }

enum { SoundSong, SoundCustom, SoundFollow }; // setup.sound[].custom

// Suivre n'a de sens que derrière une piste FM : sinon, c'est le son du morceau
static int modeOf(int track)
{
    int mode = setup.sound[track].custom, from = sourceOf(track);
    return mode == SoundFollow && (from < 0 || !isFm(from)) ? SoundSong : mode;
}

// L'instrument de la ROM que joue une piste MoonSound Wave, 0 si c'est un sample ou s'il n'y a pas de ROM
static int programOf(int track);

// La rythmique garde ses hauteurs quand la piste a une vraie batterie : en MIDI, et dans la ROM d'ondes
static BOOL isKit(int track)
{
    return sourceOf(track) >= 0 && isDrums(sourceOf(track)) && (track >= ROUTE_MIDI || (isWave(track) && modeOf(track) != SoundCustom && programOf(track)));
}

// Un son qui n'est plus tout à fait celui du morceau
static BOOL isTuned(int track)
{
    const ROUTE_SOUND *sound = &setup.sound[track];
    return sound->custom == SoundCustom || sound->octave || sound->cents;
}

@interface kssObject (PatchBay)
- (void)patchSet:(const ROUTES *)routes;
- (void)patchDrums:(float *)level of:(int)track; // HH, CYM, TOM, SD, BD
- (float)patchLevel:(int)track hz:(float *)hz; // ce que le morceau demande à la piste, câbles ou non
- (void)patchWave:(int8_t *)wave channel:(int)channel; // l'onde que le morceau donne à une voie du SCC
- (int)patchSamples:(uint8_t *)used;           // les samples MoonSound que le morceau a joués, sur 512
- (NSData *)patchSample:(int)number loop:(int *)loop;
- (NSString *)patchSongName;
- (int)patchInstrument:(int)track sound:(ROUTE_SOUND *)sound nearest:(int *)nearest; // voir ROUTE_read_instrument
- (BOOL)patchHasRom; // la ROM d'ondes de la MoonSound est là
@end

@implementation kssObject (PatchBay)

- (void)patchSet:(const ROUTES *)routes { KSSPLAY_set_routes(kssplay, routes); }

- (float)patchLevel:(int)track hz:(float *)hz
{
    float level = 0.0f;
    *hz = m_fileOpen ? KSSPLAY_get_note(kssplay, track, &level) : 0.0f;
    return level;
}

- (void)patchDrums:(float *)level of:(int)track
{
    memset(level, 0, ROUTE_DRUMS * sizeof(float));
    if (!m_fileOpen) return;
    if (track == ROUTE_NOISE) KSSPLAY_get_noise_drums(kssplay, level);
    else KSSPLAY_get_drums(kssplay, level);
}

- (void)patchWave:(int8_t *)wave channel:(int)channel
{
    const int8_t *real = kssplay->vm->scc->wave[channel];
    BOOL flat = YES;
    for (int i = 1; i < 32; i++) if (real[i] != real[0]) flat = NO;
    if (flat) ROUTE_default_wave(channel, wave);
    else memcpy(wave, real, 32);
}

- (int)patchSamples:(uint8_t *)used { return KSSPLAY_get_samples(kssplay, used); }

- (NSData *)patchSample:(int)number loop:(int *)loop
{
    int length = KSSPLAY_read_sample(kssplay, number, NULL, 0, loop);
    NSMutableData *data = [NSMutableData dataWithLength:length * sizeof(int16_t)];
    KSSPLAY_read_sample(kssplay, number, [data mutableBytes], length, loop);
    return data;
}

- (int)patchInstrument:(int)track sound:(ROUTE_SOUND *)sound nearest:(int *)nearest
{
    return KSSPLAY_get_instrument(kssplay, track, sound, nearest);
}

- (BOOL)patchHasRom { return KSSPLAY_has_opl4_rom(kssplay) != 0; }

- (NSString *)patchSongName { return [[m_kssFile lastPathComponent] stringByDeletingPathExtension]; }

@end

// Les 128 instruments General MIDI de la ROM d'ondes. Leurs noms anglais sont ceux de tous les synthétiseurs : ils ne se traduisent pas.
static const char * const kFamilies[16] = {
    "Piano", "Chromatic Percussion", "Organ", "Guitar", "Bass", "Strings", "Ensemble", "Brass",
    "Reed", "Pipe", "Synth Lead", "Synth Pad", "Synth Effects", "Ethnic", "Percussive", "Sound Effects"
};
static const char * const kPrograms[128] = {
    "Acoustic Grand Piano", "Bright Acoustic Piano", "Electric Grand Piano", "Honky-Tonk Piano", "Electric Piano 1", "Electric Piano 2", "Harpsichord", "Clavinet",
    "Celesta", "Glockenspiel", "Music Box", "Vibraphone", "Marimba", "Xylophone", "Tubular Bell", "Dulcimer",
    "Drawbar Organ", "Percussive Organ", "Rock Organ", "Church Organ", "Reed Organ", "Accordion", "Harmonica", "Tango Accordion",
    "Nylon Guitar", "Steel Guitar", "Jazz Guitar", "Clean Guitar", "Muted Guitar", "Overdriven Guitar", "Distortion Guitar", "Guitar Harmonics",
    "Acoustic Bass", "Fingered Bass", "Picked Bass", "Fretless Bass", "Slap Bass 1", "Slap Bass 2", "Synth Bass 1", "Synth Bass 2",
    "Violin", "Viola", "Cello", "Contrabass", "Tremolo Strings", "Pizzicato Strings", "Harp", "Timpani",
    "Strings", "Slow Strings", "Synth Strings 1", "Synth Strings 2", "Choir Aahs", "Voice Oohs", "Synth Voice", "Orchestra Hit",
    "Trumpet", "Trombone", "Tuba", "Muted Trumpet", "French Horns", "Brass Section", "Synth Brass 1", "Synth Brass 2",
    "Soprano Sax", "Alto Sax", "Tenor Sax", "Baritone Sax", "Oboe", "English Horn", "Bassoon", "Clarinet",
    "Piccolo", "Flute", "Recorder", "Pan Flute", "Bottle Blow", "Shakuhachi", "Whistle", "Ocarina",
    "Square Lead", "Sawtooth Lead", "Calliope Lead", "Chiffer Lead", "Charang Lead", "Voice Lead", "5ths Lead", "Bass & Lead",
    "New Age Pad", "Warm Pad", "Polysynth Pad", "Choir Pad", "Bowed Pad", "Metallic Pad", "Halo Pad", "Sweep Pad",
    "Ice Rain", "Soundtrack", "Crystal", "Atmosphere", "Brightness", "Goblins", "Echoes", "Sci-Fi",
    "Sitar", "Banjo", "Shamisen", "Koto", "Kalimba", "Bagpipe", "Fiddle", "Shanai",
    "Tinkle Bell", "Agogo", "Steel Drums", "Woodblock", "Taiko Drum", "Melodic Tom", "Synth Drum", "Reverse Cymbal",
    "Guitar Fret Noise", "Breath Noise", "Seashore", "Bird Tweet", "Telephone Ring", "Helicopter", "Applause", "Gun Shot",
};

// Les mêmes, pour les tranches étroites de la table de mixage
static const char * const kShortPrograms[128] = {
    "Piano", "Bright Pno", "E. Grand", "HonkyTonk", "E.Piano 1", "E.Piano 2", "Harpsich.", "Clavinet",
    "Celesta", "Glocken.", "Music Box", "Vibraph.", "Marimba", "Xylophone", "Tub. Bell", "Dulcimer",
    "Drawbar", "Perc. Org.", "Rock Org.", "Church O.", "Reed Org.", "Accordion", "Harmonica", "Tango Acc.",
    "Nylon Gtr", "Steel Gtr", "Jazz Gtr", "Clean Gtr", "Muted Gtr", "Overdrive", "Distort.", "Harmonics",
    "Ac. Bass", "Fing. Bass", "Pick Bass", "Fretless", "Slap B. 1", "Slap B. 2", "Syn. B. 1", "Syn. B. 2",
    "Violin", "Viola", "Cello", "Contrab.", "Trem. Str.", "Pizzicato", "Harp", "Timpani",
    "Strings", "Slow Str.", "Syn. Str.1", "Syn. Str.2", "Choir", "Oohs", "Syn. Voice", "Orch. Hit",
    "Trumpet", "Trombone", "Tuba", "Muted Tpt", "Fr. Horns", "Brass", "Syn. Br. 1", "Syn. Br. 2",
    "Sop. Sax", "Alto Sax", "Tenor Sax", "Bari. Sax", "Oboe", "Eng. Horn", "Bassoon", "Clarinet",
    "Piccolo", "Flute", "Recorder", "Pan Flute", "Bottle", "Shakuh.", "Whistle", "Ocarina",
    "Sq. Lead", "Saw Lead", "Calliope", "Chiffer", "Charang", "Voice Ld.", "5ths Lead", "Bass+Lead",
    "New Age", "Warm Pad", "Polysynth", "Choir Pad", "Bowed Pad", "Metallic", "Halo Pad", "Sweep Pad",
    "Ice Rain", "Soundtrk.", "Crystal", "Atmosph.", "Bright.", "Goblins", "Echoes", "Sci-Fi",
    "Sitar", "Banjo", "Shamisen", "Koto", "Kalimba", "Bagpipe", "Fiddle", "Shanai",
    "Tinkle", "Agogo", "Steel Dr.", "Woodblock", "Taiko", "Mel. Tom", "Syn. Drum", "Rev. Cym.",
    "Fret Nse.", "Breath", "Seashore", "Bird", "Telephone", "Helicopt.", "Applause", "Gun Shot",
};

// Les 15 instruments de l'OPLL, et le sien
static NSString * const kFmNames[16] = { @"User", @"Violin", @"Guitar", @"Piano", @"Flute", @"Clarinet", @"Oboe", @"Trumpet",
                                         @"Organ", @"Horn", @"Synth", @"Harpsich.", @"Vibraph.", @"Syn Bass", @"Ac Bass", @"El Guitar" };

// ---------------------------------------------------------------------------
// Les samples
// ---------------------------------------------------------------------------
static int programOf(int track)
{
    const ROUTE_SOUND *sound = &setup.sound[track];
    if (!isWave(track) || ![bayEngine patchHasRom]) return 0;
    int mode = modeOf(track), nearest;
    if (mode == SoundFollow && [bayEngine patchInstrument:sourceOf(track) sound:NULL nearest:&nearest] >= 0) return ROUTE_program_like(nearest);
    if (mode != SoundCustom) return ROUTE_default_program(track - ROUTE_WAVE);
    return sound->program ? sound->program : sound->sample ? 0 : 1;
}

static const float kSampleRate = 44100.0f;
static const int kLongestSample = 30 * 44100;

// N'importe quel fichier son que macOS sait lire, en mono, de -1 à 1. Le résultat n'est jamais libéré : le moteur s'en sert.
static NSArray *soundTypes(void) { return [NSArray arrayWithObjects:@"wav", @"aif", @"aiff", @"aifc", @"caf", @"mp3", @"m4a", @"flac", nil]; }

static float *readSound(NSString *path, UInt32 *length)
{
    ExtAudioFileRef file = NULL;
    if (ExtAudioFileOpenURL((CFURLRef)[NSURL fileURLWithPath:path], &file) != noErr) return NULL;
    
    AudioStreamBasicDescription source, wanted;
    UInt32 size = sizeof(source);
    memset(&source, 0, sizeof(source));
    memset(&wanted, 0, sizeof(wanted));
    float *mono = NULL;
    if (ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &size, &source) == noErr)
    {
        UInt32 channels = source.mChannelsPerFrame == 1 ? 1 : 2;
        wanted.mSampleRate       = kSampleRate;
        wanted.mFormatID         = kAudioFormatLinearPCM;
        wanted.mFormatFlags      = kAudioFormatFlagsNativeFloatPacked;
        wanted.mChannelsPerFrame = channels;
        wanted.mBitsPerChannel   = 32;
        wanted.mBytesPerFrame    = channels * sizeof(float);
        wanted.mFramesPerPacket  = 1;
        wanted.mBytesPerPacket   = channels * sizeof(float);
        if (ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, sizeof(wanted), &wanted) == noErr)
        {
            float part[4096 * 2];
            mono = malloc(kLongestSample * sizeof(float));
            *length = 0;
            while (mono && *length < (UInt32)kLongestSample)
            {
                AudioBufferList buffers;
                buffers.mNumberBuffers = 1;
                buffers.mBuffers[0].mNumberChannels = channels;
                buffers.mBuffers[0].mDataByteSize = 4096 * channels * sizeof(float);
                buffers.mBuffers[0].mData = part;
                UInt32 frames = MIN(4096u, (UInt32)kLongestSample - *length);
                if (ExtAudioFileRead(file, &frames, &buffers) != noErr || frames == 0) break;
                for (UInt32 i = 0; i < frames; i++)
                    mono[(*length)++] = channels == 1 ? part[i] : (part[i * 2] + part[i * 2 + 1]) * 0.5f;
            }
            if (*length < 16) { free(mono); mono = NULL; }
        }
    }
    ExtAudioFileDispose(file);
    if (mono)
    {
        // Tous au même niveau, sans leur composante continue
        float *kept = realloc(mono, *length * sizeof(float)), middle = 0, peak = 0;
        if (kept) mono = kept;
        for (UInt32 i = 0; i < *length; i++) middle += mono[i] / *length;
        for (UInt32 i = 0; i < *length; i++) peak = MAX(peak, fabsf(mono[i] - middle));
        for (UInt32 i = 0; i < *length; i++) mono[i] = peak > 0 ? (mono[i] - middle) / peak : 0;
    }
    return mono;
}

// Toujours une nouvelle fiche, jamais libérée : le moteur lit peut-être encore l'ancienne. Le son lui-même est partagé.
static void setSample(int track, const float *data, UInt32 length, float hz, UInt32 loop)
{
    ROUTE_SAMPLE *sample = malloc(sizeof(ROUTE_SAMPLE));
    if (!sample) return;
    sample->data = data;
    sample->length = length;
    sample->rate = kSampleRate;
    sample->hz = hz;
    sample->loop = MIN(loop, length);
    setup.sound[track].sample = sample;
    setup.sound[track].custom = 1;
}

static uint32_t word32(const uint8_t *p) { return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; }

// Un WAV peut dire quelle note il joue et où il boucle (morceau « smpl »). from, to : en échantillons à 44100 Hz ; to 0 : aucune
// boucle. hz 0 : pas dit, ou le do central que beaucoup d'outils écrivent sans y penser.
static void readWavNotes(NSString *path, float *hz, UInt32 *from, UInt32 *to)
{
    NSData *file = [NSData dataWithContentsOfFile:path];
    const uint8_t *b = [file bytes];
    const uint64_t size = [file length];
    uint32_t rate = 0;
    *hz = 0;
    *from = *to = 0;
    if (size < 12 || memcmp(b, "RIFF", 4) || memcmp(b + 8, "WAVE", 4)) return;
    for (uint64_t at = 12; at + 8 <= size; )
    {
        const uint8_t *part = b + at + 8;
        const uint64_t length = word32(b + at + 4), room = size - at - 8;
        if (!memcmp(b + at, "fmt ", 4) && length >= 16 && room >= 16) rate = word32(part + 4);
        if (!memcmp(b + at, "smpl", 4) && length >= 36 && room >= 36 && rate >= 1000 && rate <= 400000)
        {
            const uint32_t note = word32(part + 12), fine = word32(part + 16);
            const double scale = kSampleRate / rate;
            if (note < 128 && (note != 60 || fine)) *hz = 440 * exp2f((note + fine / 4294967296.0f - 69) / 12);
            if (word32(part + 28) && length >= 60 && room >= 60)
            {
                const uint32_t start = word32(part + 44), end = word32(part + 48);
                if (end > start + 1 && end < kLongestSample)
                {
                    *from = (UInt32)lround(start * scale);
                    *to = *from + (UInt32)MAX(2, lround((end - start + 1.0) * scale)); // la durée de la boucle d'abord : c'est elle qui fait la note
                }
            }
            return;
        }
        at += 8 + length + (length & 1);
    }
}

static void setZipPlace(int track, NSString *place)
{
    NSString *kept = [place copy];
    [zipPlaces[track - ROUTE_WAVE] release];
    zipPlaces[track - ROUTE_WAVE] = kept;
}

// hz 0 : à trouver. loop négatif : aucune
static BOOL loadSample(int track, NSString *path, float hz, int loop)
{
    UInt32 length = 0;
    float *data = readSound(path, &length);
    if (!data) return NO;
    float written;
    UInt32 from, to;
    readWavNotes(path, &written, &from, &to);
    if (to && from + 1 < length)
    {
        // La conversion à 44100 Hz peut perdre quelques échantillons à la fin : la boucle, plus courte, sonnerait faux
        float *longer = length < to && to - length < 512 ? realloc(data, to * sizeof(float)) : NULL;
        if (longer)
        {
            data = longer;
            for (; length < to; length++) data[length] = length >= to - from ? data[length - (to - from)] : 0;
        }
        length = MIN(length, to); // rien ne s'entend après la boucle
        if (hz <= 0 && loop < 0) loop = (int)from;
    }
    if (hz <= 0) hz = written;
    if (hz <= 0) hz = ROUTE_pitch(data, (int)length, loop < 0 ? (int)length : loop, kSampleRate);
    if (hz <= 0) hz = 261.63f; // un bruit n'a pas de note : on dit do
    setSample(track, data, length, hz, loop < 0 ? length : (UInt32)loop);
    NSString *kept = [path copy];
    [samplePaths[track - ROUTE_WAVE] release];
    samplePaths[track - ROUTE_WAVE] = kept;
    setZipPlace(track, nil);
    setup.sound[track].program = 0;
    return YES;
}

static NSString *samplesFolder(void)
{
    return [[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) objectAtIndex:0]
            stringByAppendingPathComponent:@"KSS-X/Samples"];
}

// ---------------------------------------------------------------------------
// Les zip de samples
// ---------------------------------------------------------------------------

// Le zip qui contient ce fichier, et le chemin du fichier dans le zip
static NSString *zipOf(NSString *place, NSString **inside)
{
    for (NSString *path = [place stringByDeletingLastPathComponent]; [path length] > 1; path = [path stringByDeletingLastPathComponent])
    {
        if (![KSSArchive isArchive:path]) continue;
        if (inside) *inside = [place substringFromIndex:[path length] + 1];
        return path;
    }
    return nil;
}

static NSArray *soundsInZip(NSString *zip)
{
    NSMutableArray *sounds = [NSMutableArray array];
    // macOS glisse dans ses zip des fichiers « ._ » qui ont la bonne extension, mais aucun son
    for (NSString *place in [KSSArchive filesInArchive:zip withExtensions:soundTypes()])
        if (![[place lastPathComponent] hasPrefix:@"._"]) [sounds addObject:place];
    return sounds;
}

// Le zip ouvert, commun à toutes les pistes MoonSound Wave : on l'ouvre une fois, et chacune y prend son sample
static NSString *openedZip;
static NSString *listedZip;
static NSArray *listedRows; // une ligne par dossier et par son : @"title", et @"place" si c'est un son

static void setOpenedZip(NSString *zip)
{
    NSString *kept = [zip copy];
    [openedZip release];
    openedZip = kept;
    [listedZip release]; // à relire, même si c'est le même : il a pu être refait
    listedZip = nil;
}

// Relue seulement quand le zip change. nil s'il n'est plus là
static NSArray *zipRows(void)
{
    if (!openedZip) return nil;
    if ([openedZip isEqualToString:listedZip]) return listedRows;
    listedZip = [openedZip copy];
    [listedRows release];
    listedRows = nil;
    if (![KSSArchive isArchive:openedZip]) return nil;
    
    NSMutableArray *rows = [NSMutableArray array];
    NSMutableArray *folders = [NSMutableArray array];
    NSArray *sounds = soundsInZip(listedZip);
    for (NSString *one in sounds)
    {
        NSString *folder = [one stringByDeletingLastPathComponent];
        if (![folders containsObject:folder]) [folders addObject:folder];
    }
    for (NSString *folder in folders)
    {
        if (![folder isEqualToString:listedZip])
            [rows addObject:[NSDictionary dictionaryWithObject:[folder substringFromIndex:[listedZip length] + 1] forKey:@"title"]];
        for (NSString *one in sounds)
            if ([[one stringByDeletingLastPathComponent] isEqualToString:folder])
                [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:[[one lastPathComponent] stringByDeletingPathExtension], @"title", one, @"place", nil]];
    }
    listedRows = [rows copy];
    return listedRows;
}

// Le sample est copié à côté des autres : il sera là la prochaine fois, même si le zip a bougé
static BOOL loadFromZip(int track, NSString *place)
{
    NSString *inside = nil, *zip = zipOf(place, &inside);
    NSData *data = zip ? [KSSArchive dataWithContentsOfFile:place] : nil;
    if ([data length] == 0) return NO;
    
    NSString *folder = [samplesFolder() stringByAppendingPathComponent:[[zip lastPathComponent] stringByDeletingPathExtension]];
    for (NSString *part in [[inside stringByDeletingLastPathComponent] pathComponents])
        if (![part isEqualToString:@".."] && ![part isEqualToString:@"/"]) folder = [folder stringByAppendingPathComponent:part];
    if (![[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL]) return NO;
    
    // Un autre zip du même nom ne doit pas changer un sample déjà en service
    NSString *name = [[inside lastPathComponent] stringByDeletingPathExtension], *type = [inside pathExtension], *path = nil;
    for (int i = 1; i < 100; i++)
    {
        NSString *file = i == 1 ? name : [NSString stringWithFormat:@"%@ %d", name, i];
        path = [folder stringByAppendingPathComponent:[file stringByAppendingPathExtension:type]];
        NSData *there = [NSData dataWithContentsOfFile:path];
        if ([there isEqualToData:data]) break;
        if (there) continue;
        if (![data writeToFile:path atomically:YES]) return NO;
        break;
    }
    if (!loadSample(track, path, 0, -1)) return NO;
    setZipPlace(track, place);
    return YES;
}

// Un sample du morceau devient un fichier WAV, pour le retrouver la prochaine fois
static NSString *keepSample(NSData *data, NSString *name)
{
    NSString *folder = samplesFolder();
    if (![[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL]) return nil;
    
    uint32_t bytes = (uint32_t)[data length], rate = 44100, second = rate * 2, riff = bytes + 36, format = 16;
    uint16_t pcm = 1, one = 1, frame = 2, bits = 16;
    NSMutableData *wav = [NSMutableData data];
    [wav appendBytes:"RIFF" length:4];     [wav appendBytes:&riff length:4];
    [wav appendBytes:"WAVEfmt " length:8]; [wav appendBytes:&format length:4];
    [wav appendBytes:&pcm length:2];       [wav appendBytes:&one length:2];
    [wav appendBytes:&rate length:4];      [wav appendBytes:&second length:4];
    [wav appendBytes:&frame length:2];     [wav appendBytes:&bits length:2];
    [wav appendBytes:"data" length:4];     [wav appendBytes:&bytes length:4];
    [wav appendData:data];
    NSString *path = [folder stringByAppendingPathComponent:[name stringByAppendingString:@".wav"]];
    return [wav writeToFile:path atomically:YES] ? path : nil;
}

// ---------------------------------------------------------------------------
// Garder et rendre les réglages
// ---------------------------------------------------------------------------
static void likeMidi(ROUTES *routes);
static void sendMidi(int place);
static NSArray *ownOf(const Midi *m);

static void applySetup(void)
{
    ROUTES routes = setup;
    likeMidi(&routes);
    for (int i = 0; i < ROUTE_TRACKS; i++) if (bypassed || (setup.to[i] >= 0 && isMissing(setup.to[i]))) routes.to[i] = -1;
    [bayEngine patchSet:&routes];
    
    // Un câble déplacé peut faire cesser SUIVRE : l'appareil retrouve son son de base
    for (int i = 0; i < ROUTE_MIDIS; i++)
    {
        BOOL follows = midis[i].used && modeOf(ROUTE_MIDI + i) == SoundFollow;
        if (follows == midis[i].following) continue;
        midis[i].following = follows;
        if (midis[i].used) sendMidi(i);
    }
}

// samples : avec le son lui-même, pour un fichier qui se suffit
static NSDictionary *describeSetup(BOOL samples)
{
    NSMutableArray *saved = [NSMutableArray array];
    for (int i = 0; i < ROUTE_TRACKS; i++)
        if (setup.to[i] >= 0) [saved addObject:[NSArray arrayWithObjects:[NSNumber numberWithInt:i], [NSNumber numberWithInt:setup.to[i]], nil]];
    
    NSMutableDictionary *sounds = [NSMutableDictionary dictionary];
    for (int i = 0; i < ROUTE_TRACKS; i++)
    {
        const ROUTE_SOUND *s = &setup.sound[i];
        BOOL drawn = s->custom || (i < ROUTE_WAVE && i >= ROUTE_SCC && s->op[1].ar) || s->sample || s->program; // un son mis de côté compte aussi
        if (!isTuned(i) && !drawn) continue;
        NSMutableDictionary *one = [NSMutableDictionary dictionary];
        [one setObject:[NSNumber numberWithInt:s->custom] forKey:@"custom"];
        [one setObject:[NSNumber numberWithInt:s->octave] forKey:@"octave"];
        [one setObject:[NSNumber numberWithInt:s->cents] forKey:@"cents"];
        if (i >= ROUTE_SCC && i < ROUTE_OPLL) [one setObject:[NSData dataWithBytes:s->wave length:32] forKey:@"wave"];
        if (isFm(i))
        {
            [one setObject:[NSData dataWithBytes:s->op length:sizeof(s->op)] forKey:@"operators"];
            [one setObject:[NSNumber numberWithInt:s->feedback] forKey:@"feedback"];
            [one setObject:[NSNumber numberWithInt:s->additive] forKey:@"additive"];
            [one setObject:[NSNumber numberWithInt:instruments[i]] forKey:@"instrument"];
        }
        if (s->program) [one setObject:[NSNumber numberWithInt:s->program] forKey:@"program"];
        if (isWave(i) && s->sample && samplePaths[i - ROUTE_WAVE])
        {
            [one setObject:samplePaths[i - ROUTE_WAVE] forKey:@"sample"];
            if (zipPlaces[i - ROUTE_WAVE]) [one setObject:zipPlaces[i - ROUTE_WAVE] forKey:@"zip"];
            [one setObject:[NSNumber numberWithFloat:s->sample->hz] forKey:@"hz"];
            [one setObject:[NSNumber numberWithInt:s->sample->loop < s->sample->length ? (int)s->sample->loop : -1] forKey:@"loop"];
            if (samples)
            {
                NSMutableData *data = [NSMutableData dataWithLength:s->sample->length * sizeof(int16_t)];
                int16_t *to = [data mutableBytes];
                for (UInt32 k = 0; k < s->sample->length; k++) to[k] = (int16_t)lroundf(MAX(-1, MIN(1, s->sample->data[k])) * 32767);
                [one setObject:data forKey:@"data"];
            }
        }
        [sounds setObject:one forKey:[NSString stringWithFormat:@"%d", i]];
    }
    NSMutableArray *devices = [NSMutableArray array];
    for (int i = 0; i < ROUTE_MIDIS; i++)
    {
        const Midi *m = &midis[i];
        const ROUTE_SOUND *sound = &setup.sound[ROUTE_MIDI + i];
        if (!m->used) continue;
        NSArray *names = samples ? [midiNames soundsOf:m->table] : nil;
        [devices addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                            [NSNumber numberWithInt:i], @"place", [NSNumber numberWithInt:m->identifier], @"id", m->name, @"name",
                            [NSNumber numberWithInt:m->channel], @"channel", [NSNumber numberWithInt:m->program], @"program",
                            [NSNumber numberWithInt:m->volume], @"volume", [NSNumber numberWithInt:sound->bend], @"bend",
                            [NSNumber numberWithInt:sound->follow], @"follow", [NSNumber numberWithInt:m->bank], @"bank",
                            [NSNumber numberWithInt:sound->custom == SoundFollow], @"instruments", ownOf(m), @"own",
                            m->table, m->table ? @"table" : nil, names, names ? @"tableSounds" : nil, nil]];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:saved, @"cables", sounds, @"sounds", devices, @"midi", nil];
}

static void saveSetup(void)
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSDictionary *all = describeSetup(NO);
    [defaults setObject:[all objectForKey:@"cables"] forKey:@"patchCables"];
    [defaults setObject:[all objectForKey:@"sounds"] forKey:@"patchSounds"];
    [defaults setObject:[all objectForKey:@"midi"] forKey:@"patchMidi"];
    [defaults setBool:bypassed forKey:@"patchBypass"];
    if (openedZip) [defaults setObject:openedZip forKey:@"patchZip"];
}

static int within(int value, int low, int high) { return value < low ? low : value > high ? high : value; }

// Tout peut venir d'un fichier abîmé : on ne garde que ce qui a la bonne forme
static id ofClass(id object, Class wanted) { return [object isKindOfClass:wanted] ? object : nil; }

static void sendMidi(int place)
{
    const Midi *m = &midis[place];
    [kssMidi setSlot:place device:m->identifier name:m->used ? m->name : nil channel:m->channel bank:m->bank program:m->program follow:modeOf(ROUTE_MIDI + place) == SoundFollow volume:m->volume];
}

// Les sons de l'appareil dans sa table, ou nil avec les noms du General MIDI
static NSArray *tableOf(const Midi *m) { return m->table ? [midiNames soundsOf:m->table] : nil; }

static BOOL isSound(NSDictionary *one, const Midi *m)
{
    return [[one objectForKey:@"program"] intValue] == m->program && [[one objectForKey:@"bank"] intValue] == m->bank;
}

static NSString *soundOf(const Midi *m)
{
    NSArray *table = tableOf(m);
    if (!table) return [NSString stringWithFormat:@"%d  %s", m->program, kPrograms[m->program - 1]];
    for (NSDictionary *one in table)
        if (isSound(one, m)) return [NSString stringWithFormat:@"%d  %@", m->program, [one objectForKey:@"name"]];
    return [NSString stringWithFormat:@"%d", m->program];
}

static NSArray *ownOf(const Midi *m)
{
    NSMutableArray *all = [NSMutableArray array];
    for (int i = 1; i < 16; i++)
        if (m->own[i].program) [all addObject:[NSArray arrayWithObjects:[NSNumber numberWithInt:i], [NSNumber numberWithInt:m->own[i].program],
                                               [NSNumber numberWithInt:m->own[i].bank], nil]];
    return all;
}

// Avant le premier et après le dernier : le son choisi sur l'appareil
static void stepProgram(Midi *m, int step)
{
    NSArray *table = tableOf(m);
    int count = table ? (int)[table count] : 128, now = m->program;
    if (table && now)
    {
        now = 0;
        for (int i = 0; i < count && !now; i++) if (isSound([table objectAtIndex:i], m)) now = i + 1;
    }
    now = (now + step + count + 1) % (count + 1);
    m->program = now && table ? [[[table objectAtIndex:now - 1] objectForKey:@"program"] intValue] : now;
    m->bank = now && table ? [[[table objectAtIndex:now - 1] objectForKey:@"bank"] intValue] : -1;
}

// Le son de l'appareil pour un instrument de l'OPLL (1-15) : celui qu'on a choisi, sinon celui dont le nom ressemble, sinon le son
// de base. automatic : sans tenir compte du choix
static ROUTE_MIDI_SOUND soundLike(const Midi *m, int instrument, BOOL automatic)
{
    ROUTE_MIDI_SOUND like = { (uint8_t)m->program, (int16_t)m->bank };
    if (m->own[instrument & 15].program && !automatic) return m->own[instrument & 15];
    if (!tableOf(m))
    {
        like.program = (uint8_t)ROUTE_program_like(instrument);
        like.bank = -1;
        return like;
    }
    NSDictionary *one = [midiNames soundLike:instrument in:m->table];
    if (one)
    {
        like.program = (uint8_t)[[one objectForKey:@"program"] intValue];
        like.bank = (int16_t)[[one objectForKey:@"bank"] intValue];
    }
    return like;
}

static void likeMidi(ROUTES *routes)
{
    memset(routes->midi, 0, sizeof(routes->midi));
    for (int i = 0; i < ROUTE_MIDIS; i++)
        for (int n = 1; n < 16 && midis[i].used && modeOf(ROUTE_MIDI + i) == SoundFollow; n++) routes->midi[i][n] = soundLike(&midis[i], n, NO);
}

// Le même appareil, avec le son qu'il prend pour cet instrument
static Midi playing(const Midi *m, int instrument)
{
    Midi now = *m;
    if (instrument < 1) return now;
    ROUTE_MIDI_SOUND like = soundLike(m, instrument, NO);
    now.program = like.program;
    now.bank = like.bank;
    return now;
}

// Le même numéro de son, dans une banque que la nouvelle table connaît
static void setTable(Midi *m, NSString *name)
{
    name = [name copy];
    [m->table release];
    m->table = name;
    memset(m->own, 0, sizeof(m->own)); // ils venaient de l'autre table
    int bank = -1;
    BOOL found = NO;
    for (NSDictionary *one in tableOf(m))
    {
        if ([[one objectForKey:@"program"] intValue] != m->program) continue;
        if (isSound(one, m)) return;
        if (!found) bank = [[one objectForKey:@"bank"] intValue];
        found = YES;
    }
    m->bank = bank;
}

static int numberIn(NSDictionary *one, NSString *key, int low, int high)
{
    return within([ofClass([one objectForKey:key], [NSNumber class]) intValue], low, high);
}

static void adoptMidi(NSArray *devices)
{
    for (int i = 0; i < ROUTE_MIDIS; i++)
    {
        [midis[i].name release];
        [midis[i].table release];
        memset(&midis[i], 0, sizeof(Midi));
    }
    for (id one in devices)
    {
        NSString *name = [ofClass(one, [NSDictionary class]) objectForKey:@"name"];
        if (![name isKindOfClass:[NSString class]]) continue;
        int place = numberIn(one, @"place", 0, ROUTE_MIDIS - 1);
        Midi *m = &midis[place];
        if (m->used) continue;
        m->used = YES;
        m->identifier = [ofClass([one objectForKey:@"id"], [NSNumber class]) intValue];
        m->name = [name copy];
        m->channel = numberIn(one, @"channel", 1, 16);
        m->program = numberIn(one, @"program", 0, 128);
        m->volume = numberIn(one, @"volume", 0, 127);
        m->bank = [one objectForKey:@"bank"] ? numberIn(one, @"bank", -1, 16383) : -1;
        // Un patch venu d'ailleurs apporte sa table. Celle qu'on a déjà passe avant
        NSString *table = ofClass([one objectForKey:@"table"], [NSString class]);
        if (table && ![midiNames soundsOf:table]) table = [midiNames keep:[one objectForKey:@"tableSounds"] as:table];
        m->table = [table copy];
        setup.sound[ROUTE_MIDI + place].custom = numberIn(one, @"instruments", 0, 1) ? SoundFollow : SoundSong;
        for (id own in ofClass([one objectForKey:@"own"], [NSArray class]))
        {
            // instrument de l'OPLL, son, banque
            if (![own isKindOfClass:[NSArray class]] || [own count] != 3) continue;
            int instrument = [ofClass([own objectAtIndex:0], [NSNumber class]) intValue];
            if (instrument < 1 || instrument > 15) continue;
            m->own[instrument].program = (uint8_t)within([ofClass([own objectAtIndex:1], [NSNumber class]) intValue], 0, 128);
            m->own[instrument].bank = (int16_t)within([ofClass([own objectAtIndex:2], [NSNumber class]) intValue], -1, 16383);
        }
        setup.sound[ROUTE_MIDI + place].bend = (uint8_t)numberIn(one, @"bend", 0, 1);
        setup.sound[ROUTE_MIDI + place].follow = (uint8_t)numberIn(one, @"follow", 0, 1);
    }
    for (int i = 0; i < ROUTE_MIDIS; i++) sendMidi(i);
}

static void adoptSetup(NSArray *cables, NSDictionary *sounds, NSArray *devices)
{
    memset(&setup, 0, sizeof(setup));
    memset(setup.to, -1, sizeof(setup.to));
    memset(instruments, 0, sizeof(instruments));
    for (int i = 0; i < kWaves; i++)
    {
        [samplePaths[i] release];
        samplePaths[i] = nil;
        setZipPlace(ROUTE_WAVE + i, nil);
    }
    adoptMidi(devices);
    for (id cable in cables)
    {
        if (![cable isKindOfClass:[NSArray class]] || [cable count] != 2) continue;
        int from = [ofClass([cable objectAtIndex:0], [NSNumber class]) intValue], to = [ofClass([cable objectAtIndex:1], [NSNumber class]) intValue];
        if (from < 0 || to < 0 || from >= ROUTE_TRACKS || to >= ROUTE_TRACKS || from == to || !canSend(from) || !canReceive(to) || !exists(to) || setup.to[from] >= 0 || sourceOf(to) >= 0) continue;
        setup.to[from] = (int8_t)to;
    }
    for (int i = 0; i < ROUTE_TRACKS; i++)
    {
        NSDictionary *one = [sounds objectForKey:[NSString stringWithFormat:@"%d", i]];
        if (![one isKindOfClass:[NSDictionary class]]) continue;
        ROUTE_SOUND *s = &setup.sound[i];
        s->octave = (int8_t)within([ofClass([one objectForKey:@"octave"], [NSNumber class]) intValue], -2, 2);
        s->cents = (int8_t)within([ofClass([one objectForKey:@"cents"], [NSNumber class]) intValue], -100, 100);
        if (i >= ROUTE_MIDI) continue; // le reste est avec son appareil, dans adoptMidi()
        NSData *wave = ofClass([one objectForKey:@"wave"], [NSData class]), *operators = ofClass([one objectForKey:@"operators"], [NSData class]);
        int mode = within([ofClass([one objectForKey:@"custom"], [NSNumber class]) intValue], SoundSong, SoundFollow);
        BOOL complete = NO;
        if (i >= ROUTE_SCC && i < ROUTE_OPLL && [wave length] == 32)
        {
            memcpy(s->wave, [wave bytes], 32);
            complete = YES;
        }
        if (isFm(i) && [operators length] == sizeof(s->op))
        {
            memcpy(s->op, [operators bytes], sizeof(s->op));
            s->feedback = [ofClass([one objectForKey:@"feedback"], [NSNumber class]) intValue] & 7;
            s->additive = [ofClass([one objectForKey:@"additive"], [NSNumber class]) intValue] & 1;
            instruments[i] = (unsigned char)within([ofClass([one objectForKey:@"instrument"], [NSNumber class]) intValue], 0, 15);
            complete = YES;
        }
        NSString *sample = ofClass([one objectForKey:@"sample"], [NSString class]);
        if (isWave(i) && sample)
        {
            float hz = [ofClass([one objectForKey:@"hz"], [NSNumber class]) floatValue];
            int loop = [ofClass([one objectForKey:@"loop"], [NSNumber class]) intValue];
            NSData *data = ofClass([one objectForKey:@"data"], [NSData class]);
            complete = loadSample(i, sample, hz, loop);
            // Venu d'un autre Mac, ou déplacé depuis : le fichier de la baie en a une copie
            if (!complete && [data length])
            {
                NSString *copy = keepSample(data, [[sample lastPathComponent] stringByDeletingPathExtension]);
                complete = copy && loadSample(i, copy, hz, loop);
            }
            if (complete) setZipPlace(i, ofClass([one objectForKey:@"zip"], [NSString class]));
        }
        if (isWave(i) && [ofClass([one objectForKey:@"program"], [NSNumber class]) intValue])
        {
            s->program = (uint8_t)within([ofClass([one objectForKey:@"program"], [NSNumber class]) intValue], 1, 128);
            complete = YES;
        }
        s->custom = (uint8_t)(mode == SoundCustom && !complete ? SoundSong : mode == SoundFollow && !canFollow(i) ? SoundSong : mode);
    }
}

// Pas de zip ouvert, ou il a disparu : celui d'où viennent les samples de cette baie
static void findZip(void)
{
    if (openedZip && [KSSArchive isArchive:openedZip]) return;
    for (int i = 0; i < kWaves; i++)
    {
        NSString *zip = zipOf(zipPlaces[i], NULL);
        if (zip) { setOpenedZip(zip); return; }
    }
}

static void loadSetup(void)
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    setOpenedZip([defaults stringForKey:@"patchZip"]);
    adoptSetup([defaults arrayForKey:@"patchCables"], [defaults dictionaryForKey:@"patchSounds"], [defaults arrayForKey:@"patchMidi"]);
    findZip();
    bypassed = [defaults boolForKey:@"patchBypass"];
}

// ---------------------------------------------------------------------------
// Les fichiers .kssxpatch : les câbles, les sons et les samples
// ---------------------------------------------------------------------------
static NSString * const kPatchExtension = @"kssxpatch";

static BOOL writePatch(NSString *path)
{
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:describeSetup(YES)];
    [all setObject:@"KSS-X patchbay" forKey:@"format"];
    [all setObject:[NSNumber numberWithInt:1] forKey:@"version"];
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:all format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    return data && [data writeToFile:path atomically:YES];
}

static BOOL readPatch(NSString *path)
{
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSDictionary *all = data ? ofClass([NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL], [NSDictionary class]) : nil;
    if (![[all objectForKey:@"format"] isEqual:@"KSS-X patchbay"]) return NO;
    adoptSetup(ofClass([all objectForKey:@"cables"], [NSArray class]), ofClass([all objectForKey:@"sounds"], [NSDictionary class]), ofClass([all objectForKey:@"midi"], [NSArray class]));
    findZip();
    return YES;
}

// ---------------------------------------------------------------------------
// Les réglages d'une piste, à droite. On refait leur liste à chaque dessin et à chaque clic : rien à tenir à jour.
// ---------------------------------------------------------------------------
typedef enum {
    KnobSong, KnobCustom, KnobFollow, KnobOctave, KnobCents,
    KnobWave, KnobShape,                                    // SCC
    KnobInstrument, KnobOperator, KnobFeedback, KnobAdditive, // FM
    KnobSample, KnobProgram, KnobStep, KnobLoad, KnobGrab, KnobLoop, KnobNote, KnobOther, KnobList, // Wave
    KnobDevice, KnobChannel, KnobTable, KnobTone, KnobToneStep, KnobVolume, KnobBend, KnobLevel, KnobTest, KnobRemove // MIDI
} KnobKind;

enum { OpMult, OpLevel, OpAR, OpDR, OpSL, OpRR, OpKSL, OpWave, OpAM, OpVIB, OpSUS, OpKSR, OpCount };

typedef struct {
    KnobKind kind;
    int index;      // lequel : octave, forme, instrument, demi-ton ; opérateur * 16 + réglage
    int low, high;  // curseurs
    NSRect rect;
    BOOL off;       // sans effet ici
} Knob;

static const CGFloat kRowH = 18; // une ligne de la liste des samples
#define MOST_KNOBS 64
static const char * const kOpNames[OpCount] = { "MULT", "LEVEL", "AR", "DR", "SL", "RR", "KSL", "WAVE", "AM", "VIB", "SUS", "KSR" };
static const int kOpHigh[OpCount] = { 15, 63, 15, 15, 15, 15, 3, 7, 1, 1, 1, 1 };

static uint8_t *operatorValue(ROUTE_OPERATOR *op, int field)
{
    uint8_t *all[OpCount] = { &op->mult, &op->tl, &op->ar, &op->dr, &op->sl, &op->rr, &op->ksl, &op->wave, &op->am, &op->vib, &op->sus, &op->ksr };
    return all[field];
}

static int listKnobs(int track, Knob *knobs)
{
    int count = 0;
    if (track < 0 || isDrums(track)) return 0;
    const BOOL kit = isKit(track);
    const CGFloat x = kSideX + 13, w = kSideW - 26, right = x + w;
#define ADD(k, i, lo, hi, X, Y, W, H, dead) do { Knob knob = { k, i, lo, hi, NSMakeRect(X, Y, W, H), dead }; knobs[count++] = knob; } while (0)
    CGFloat y = kSideY + 38;
    if (track >= ROUTE_MIDI)
    {
        ADD(KnobDevice, 0, 0, 0, x, y, w, 24, NO);
        ADD(KnobChannel, -1, 0, 0, right - 104, y + 40, 26, 24, NO);
        ADD(KnobChannel, 1, 0, 0, right - 26, y + 40, 26, 24, NO);
        const int from = sourceOf(track);
        ADD(KnobFollow, 0, 0, 0, x + 46, y + 72, 58, 21, from < 0 || !isFm(from));
        ADD(KnobTable, 0, 0, 0, x + 110, y + 72, w - 110, 21, NO);
        ADD(KnobToneStep, -1, 0, 0, x, y + 98, 26, 24, NO);
        ADD(KnobTone, 0, 0, 0, x + 30, y + 98, w - 60, 24, NO);
        ADD(KnobToneStep, 1, 0, 0, right - 26, y + 98, 26, 24, NO);
        ADD(KnobVolume, 0, 0, 127, x, y + 140, w, 17, NO);
        ADD(KnobBend, 0, 0, 0, x, y + 176, w / 2 - 3, 24, kit);
        ADD(KnobLevel, 0, 0, 0, x + w / 2 + 3, y + 176, w / 2 - 3, 24, kit);
        ADD(KnobTest, 0, 0, 0, x, y + 218, w / 2 - 3, 24, isMissing(track));
        ADD(KnobRemove, 0, 0, 0, x + w / 2 + 3, y + 218, w / 2 - 3, 24, NO);
    }
    else if (track >= ROUTE_SCC)
    {
        const BOOL three = canFollow(track);
        const CGFloat wide = three ? (w - 12) / 3 : (w - 6) / 2;
        const int from = sourceOf(track);
        ADD(KnobSong, 0, 0, 0, x, y, wide, 22, NO);
        if (three) ADD(KnobFollow, 0, 0, 0, x + wide + 6, y, wide, 22, from < 0 || !isFm(from));
        ADD(KnobCustom, 0, 0, 0, right - wide, y, wide, 22, NO);
    }
    y += 34;
    if (track >= ROUTE_SCC && track < ROUTE_OPLL)
    {
        ADD(KnobWave, 0, 0, 0, x + 3, y, 256, 160, NO);
        for (int i = 0; i < 5; i++) ADD(KnobShape, i, 0, 0, x + i * 53.2, y + 172, 49, 26, NO);
    }
    else if (isFm(track))
    {
        for (int i = 0; i < 16; i++) ADD(KnobInstrument, i, 0, 0, x + i % 4 * 66, y + i / 4 * 23, 64, 20, NO);
        y += 122;
        const BOOL opll = track < ROUTE_OPL, opl = track >= ROUTE_OPL && track < ROUTE_MOON;
        const BOOL both = !opll && (setup.sound[track].custom == SoundFollow || setup.sound[track].additive);
        for (int op = 0; op < 2; op++)
        {
            CGFloat left = x + op * (w / 2 + 4), wide = w / 2 - 4;
            for (int f = 0; f <= OpWave; f++)
                ADD(KnobOperator, op * 16 + f, 0, f == OpWave && opll ? 1 : kOpHigh[f], left, y + f * 19, wide, 17,
                    (f == OpLevel && op == 1 && !both) || (f == OpWave && opl));
            for (int f = OpAM; f < OpCount; f++) ADD(KnobOperator, op * 16 + f, 0, 1, left + (f - OpAM) * 32, y + 157, 30, 18, NO);
        }
        ADD(KnobFeedback, 0, 0, 7, x, y + 186, w / 2 + 14, 17, NO);
        if (!opll) ADD(KnobAdditive, 0, 0, 0, right - 100, y + 185, 100, 20, NO);
    }
    else if (isWave(track))
    {
        const BOOL rom = [bayEngine patchHasRom], played = setup.sound[track].custom == SoundCustom && programOf(track) == 0 && setup.sound[track].sample;
        ADD(KnobSample, 0, 0, 0, x, y, w, 120, !played);
        if (played && zipPlaces[track - ROUTE_WAVE])
        {
            ADD(KnobOther, -1, 0, 0, x, y + 125, 26, 20, NO);
            ADD(KnobOther, 1, 0, 0, right - 26, y + 125, 26, 20, NO);
        }
        if (rom)
        {
            ADD(KnobStep, -1, 0, 0, x, y + 152, 26, 24, NO);
            ADD(KnobProgram, 0, 0, 0, x + 30, y + 152, w - 60, 24, NO);
            ADD(KnobStep, 1, 0, 0, right - 26, y + 152, 26, 24, NO);
        }
        CGFloat below = y + (rom ? 184 : 152);
        ADD(KnobLoad, 0, 0, 0, x, below, w / 2 - 3, 24, NO);
        ADD(KnobGrab, 0, 0, 0, x + w / 2 + 3, below, w / 2 - 3, 24, NO);
        if (played)
        {
            ADD(KnobLoop, 0, 0, 0, x, below + 38, w / 2 - 3, 24, NO);
            ADD(KnobNote, -1, 0, 0, x + w / 2 + 3, below + 38, 26, 24, NO);
            ADD(KnobNote, 1, 0, 0, right - 26, below + 38, 26, 24, NO);
        }
        const CGFloat top = below + 74, high = floor((kSideY + sideHeight() - 84 - 24 - top) / kRowH) * kRowH;
        if (zipRows()) ADD(KnobList, 0, 0, 0, x, top, w, high, NO);
    }
    y = kSideY + sideHeight() - 84;
    for (int i = -2; i <= 2; i++) ADD(KnobOctave, i, 0, 0, right - 5 * 34 + (i + 2) * 34 + 2, y, 32, 22, kit);
    ADD(KnobCents, 0, -100, 100, x, y + 40, w, 17, kit);
#undef ADD
    return count;
}

// Le même curseur partout : un nom, une réglette et une valeur
static void drawSlider(NSRect r, NSString *name, CGFloat nameW, NSString *text, float at, float zero, int color, BOOL off)
{
    drawText(name, NSMinX(r), NSMidY(r), 0, 9, YES, rgb(off ? 0x4a515c : 0x8d95a0, 1));
    const CGFloat valueW = 24, x = NSMinX(r) + nameW, w = r.size.width - nameW - valueW, y = NSMidY(r);
    fillRound(NSMakeRect(x, y - 2, w, 4), 2, rgb(0x0d0f12, 1));
    if (off) return;
    CGFloat from = x + w * MIN(at, zero), to = x + w * MAX(at, zero);
    fillRound(NSMakeRect(from, y - 2, MAX(2, to - from), 4), 2, rgb(color, 1));
    fillCircle(NSMakePoint(x + w * at, y), 5.5, rgb(0x0d0f12, 1));
    fillCircle(NSMakePoint(x + w * at, y), 4.5, rgb(0xd6dae0, 1));
    drawText(text, NSMaxX(r), y, 1, 10, YES, rgb(0xf2f4f7, 1));
}

static NSString *noteName(float hz)
{
    static NSString * const names[12] = { @"C", @"C#", @"D", @"D#", @"E", @"F", @"F#", @"G", @"G#", @"A", @"A#", @"B" };
    int note = (int)lroundf(69 + 12 * log2f(hz / 440));
    if (note < 0) return @"-";
    return [NSString stringWithFormat:@"%@%d", names[note % 12], note / 12 - 1];
}

// Cinq ondes toutes faites pour le SCC : sinus, triangle, dent de scie, carré, impulsion
static void shapeWave(int shape, int8_t *wave)
{
    for (int i = 0; i < 32; i++)
    {
        float x = (i + 0.5f) / 32;
        float v = shape == 0 ? sinf(x * 2 * M_PI) : shape == 1 ? (x < 0.25f ? 4 * x : x < 0.75f ? 2 - 4 * x : 4 * x - 4)
                : shape == 2 ? 1 - 2 * x : shape == 3 ? (x < 0.5f ? 1 : -1) : (x < 0.125f ? 1 : -1);
        wave[i] = (int8_t)lroundf(v * 120);
    }
}

// ---------------------------------------------------------------------------
// La vue
// ---------------------------------------------------------------------------
#define LEVEL_DELAY 4 // le moteur calcule 0,1 à 0,2 s en avance sur ce qu'on entend

@interface patchBayView : NSView <NSMenuDelegate>
{
    int8_t removed[ROUTE_TRACKS]; // pour UNDO
    BOOL   canUndo;
    int    hovered;               // piste sous la souris, ou -1
    int    dragged;               // piste d'où part le câble qu'on tire, ou -1
    BOOL   unplugged;             // ce câble était branché : le lâcher dans le vide le retire
    BOOL   moved;
    NSPoint hand;                 // son autre bout
    float  shown[ROUTE_TRACKS];  // niveaux affichés
    float  late[LEVEL_DELAY][ROUTE_TRACKS];
    float  drums[2][ROUTE_DRUMS], lateDrums[LEVEL_DELAY][2][ROUTE_DRUMS]; // les cinq percussions de l'OPLL, et du bruit du PSG
    int    tick;
    float  phase;                 // les lumières qui courent dans les câbles
    int    chosen;                // piste dont on montre les réglages, ou -1
    NSString *fileName;           // le dernier fichier, sans extension
    CGFloat listTop;              // première ligne visible de la liste des samples
    NSString *listedNow;          // le sample qu'elle met en valeur
    Knob   held;                  // réglage tenu par la souris
    BOOL   holding;
    int    hinted;                // réglage sous la souris, ou -1
    NSPoint lastDraw;
    NSTrackingArea *tracking;
}
- (void)refresh;
- (void)fitWindow;
@end

@implementation patchBayView

- (id)initWithFrame:(NSRect)frame
{
    self = [super initWithFrame:frame];
    if (self) hovered = dragged = chosen = hinted = -1;
    return self;
}

- (void)dealloc
{
    [tracking release];
    [fileName release];
    [listedNow release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

- (void)updateTrackingAreas
{
    [super updateTrackingAreas];
    if (tracking) [self removeTrackingArea:tracking];
    [tracking release];
    tracking = [[NSTrackingArea alloc] initWithRect:[self bounds]
                                            options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow
                                              owner:self userInfo:nil];
    [self addTrackingArea:tracking];
}

- (NSRect)bypassRect { return NSMakeRect(kViewW - 14 - 66, 16, 66, 22); }
- (NSRect)clearRect  { return NSMakeRect(kViewW - 14 - 66 - 6 - 66, 16, 66, 22); }

- (NSRect)saveRect   { return NSMakeRect(kViewW - 14 - 66 - 6 - 66 - 18 - 60, 16, 60, 22); }
- (NSRect)openRect   { return NSMakeRect(kViewW - 14 - 66 - 6 - 66 - 18 - 60 - 6 - 60, 16, 60, 22); }

- (int)cableCount
{
    int count = 0;
    for (int i = 0; i < ROUTE_TRACKS; i++) if (setup.to[i] >= 0) count++;
    return count;
}

- (int)trackAt:(NSPoint)p
{
    for (int i = 0; i < ROUTE_TRACKS; i++) if (NSPointInRect(p, NSInsetRect(tileRect(i), -4, -4))) return i;
    return -1;
}

#pragma mark Les câbles

- (void)changed
{
    canUndo = NO;
    applySetup();
    saveSetup();
    [self setNeedsDisplay:YES];
}

// Une prise n'accepte qu'un câble : celui qui y était s'en va
- (void)plug:(int)from into:(int)to
{
    int old = sourceOf(to);
    if (old >= 0) setup.to[old] = -1;
    setup.to[from] = (int8_t)to;
    chosen = to; // autant montrer le son qu'on vient de choisir
    
    // L'instrument de la source vient avec ses notes, sauf si on a déjà réglé un son sur cette piste
    ROUTE_SOUND *sound = &setup.sound[to];
    BOOL follows = isFm(from) && canFollow(to) && ![[NSUserDefaults standardUserDefaults] boolForKey:@"patchKeepsSound"];
    if (follows && sound->custom == SoundSong) sound->custom = SoundFollow;
    else if (!isFm(from) && sound->custom == SoundFollow) sound->custom = SoundSong;
    [self changed];
}

- (void)unplug:(int)track
{
    int from = targetOf(track) >= 0 ? track : sourceOf(track);
    if (from < 0) return;
    setup.to[from] = -1;
    [self changed];
}

- (void)clearOrUndo
{
    BOOL undo = canUndo;
    if (undo) memcpy(setup.to, removed, sizeof(setup.to));
    else
    {
        if ([self cableCount] == 0) return;
        memcpy(removed, setup.to, sizeof(setup.to));
        memset(setup.to, -1, sizeof(setup.to));
    }
    [self changed];
    canUndo = !undo;
}

#pragma mark Les fichiers

- (void)rememberName:(NSString *)path
{
    NSString *name = [[[path lastPathComponent] stringByDeletingPathExtension] copy];
    [fileName release];
    fileName = name;
}

- (void)savePatch
{
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setTitle:L(@"Save Patchbay")];
    [panel setAllowedFileTypes:[NSArray arrayWithObject:kPatchExtension]];
    [panel setNameFieldStringValue:fileName ? fileName : L(@"My Patchbay")];
    if (runPanel(panel, @"folderPatchbay") == NSModalResponseOK)
    {
        NSString *path = [[panel URL] path];
        if (writePatch(path)) [self rememberName:path];
        else [darkAlert runWithTitle:L(@"The patchbay was not saved") message:L(@"KSS-X can't write in this folder.") notes:nil
                             buttons:[NSArray arrayWithObject:L(@"OK")]];
    }
    [[self window] makeKeyAndOrderFront:nil];
}

- (void)openPatch
{
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:L(@"Open Patchbay")];
    [panel setAllowedFileTypes:[NSArray arrayWithObject:kPatchExtension]];
    if (runPanel(panel, @"folderPatchbay") == NSModalResponseOK)
    {
        NSString *path = [[panel URL] path];
        if (readPatch(path))
        {
            [self rememberName:path];
            [self changed];
            [self fitWindow];
            chosen = hovered = hinted = -1;
        }
        else [darkAlert runWithTitle:L(@"The patchbay was not opened") message:L(@"This file is not a KSS-X patchbay.") notes:nil
                             buttons:[NSArray arrayWithObject:L(@"OK")]];
    }
    [[self window] makeKeyAndOrderFront:nil];
}

#pragma mark Les réglages

- (int)knobAt:(NSPoint)p
{
    Knob knobs[MOST_KNOBS];
    int count = listKnobs(chosen, knobs);
    for (int i = 0; i < count; i++) if (!knobs[i].off && NSPointInRect(p, NSInsetRect(knobs[i].rect, -1, -1))) return i;
    return -1;
}

// Ce qu'on entend sur la piste choisie, réglage suivi compris. Renvoie le numéro de l'instrument, 0 si c'est un son à soi
- (int)heard:(ROUTE_SOUND *)heard
{
    *heard = setup.sound[chosen];
    if (modeOf(chosen) != SoundFollow) return instruments[chosen];
    int number = [bayEngine patchInstrument:sourceOf(chosen) sound:heard nearest:NULL];
    return number < 0 ? 0 : number;
}

// Le son à soi part de quelque chose : l'onde du morceau, l'instrument suivi, ou le premier
- (void)startCustom
{
    ROUTE_SOUND *sound = &setup.sound[chosen];
    if (modeOf(chosen) == SoundFollow)
    {
        if (isWave(chosen)) { sound->program = (uint8_t)programOf(chosen); sound->custom = SoundCustom; return; }
        ROUTE_SOUND heard;
        instruments[chosen] = (unsigned char)[self heard:&heard];
        *sound = heard;
    }
    if (chosen >= ROUTE_SCC && chosen < ROUTE_OPLL)
    {
        BOOL flat = YES;
        for (int i = 1; i < 32; i++) if (sound->wave[i] != sound->wave[0]) flat = NO;
        if (flat) [bayEngine patchWave:sound->wave channel:chosen - ROUTE_SCC];
    }
    else if (isFm(chosen) && sound->op[1].ar == 0 && sound->op[0].ar == 0)
    {
        instruments[chosen] = 1;
        ROUTE_instrument(1, sound);
    }
    else if (isWave(chosen) && !sound->sample && !sound->program) sound->program = (uint8_t)programOf(chosen);
    sound->custom = 1;
}

- (void)press:(NSPoint)p event:(NSEvent *)event
{
    ROUTE_SOUND *sound = &setup.sound[chosen];
    holding = YES;
    switch (held.kind)
    {
        case KnobSong:   sound->custom = SoundSong; break;
        case KnobFollow:
            if (chosen < ROUTE_MIDI) { sound->custom = SoundFollow; break; }
            sound->custom = modeOf(chosen) == SoundFollow ? SoundSong : SoundFollow;
            sendMidi(chosen - ROUTE_MIDI);
            break;
        case KnobCustom:
            if (isWave(chosen) && !sound->sample && ![bayEngine patchHasRom]) { holding = NO; [self performSelector:@selector(loadFile) withObject:nil afterDelay:0]; return; }
            // Un son déjà fait est repris tel quel
            if (sound->custom == SoundFollow && (isFm(chosen) ? sound->op[1].ar : sound->sample || sound->program)) sound->custom = SoundCustom;
            else [self startCustom];
            break;
        case KnobOctave: sound->octave = (int8_t)held.index; break;
        case KnobCents:
            if ([event clickCount] == 2) { sound->cents = 0; holding = NO; saveSetup(); }
            break;
        case KnobShape:
            shapeWave(held.index, sound->wave);
            sound->custom = 1;
            break;
        case KnobWave:
            // Dessiner par-dessus l'onde du morceau : on part d'elle
            if (!sound->custom) [bayEngine patchWave:sound->wave channel:chosen - ROUTE_SCC];
            sound->custom = 1;
            lastDraw = p;
            break;
        case KnobInstrument:
            if (held.index == 0) [self startCustom];
            else ROUTE_instrument(held.index, sound);
            instruments[chosen] = (unsigned char)held.index;
            sound->custom = 1;
            break;
        case KnobOperator:
        {
            [self startCustom];
            instruments[chosen] = 0;
            if (held.index % 16 < OpAM) break;
            uint8_t *value = operatorValue(&sound->op[held.index / 16], held.index % 16);
            *value = !*value;
            break;
        }
        case KnobFeedback:
            [self startCustom];
            instruments[chosen] = 0;
            break;
        case KnobAdditive:
            [self startCustom];
            instruments[chosen] = 0;
            sound->additive = !sound->additive;
            break;
        // Au tour suivant : le clic doit être fini avant d'ouvrir un panneau ou un menu
        case KnobLoad: holding = NO; [self performSelector:@selector(loadFile) withObject:nil afterDelay:0]; return;
        case KnobList: holding = NO; [self pressList:p]; return;
        case KnobOther: holding = NO; [self stepInZip:held.index]; return;
        case KnobGrab: holding = NO; [self performSelector:@selector(showSamples:) withObject:event afterDelay:0]; return;
        case KnobSample:
            sound->custom = 1;
            break;
        case KnobDevice: holding = NO; [self performSelector:@selector(showDevices:) withObject:event afterDelay:0]; return;
        case KnobTone:   holding = NO; [self performSelector:@selector(showPrograms:) withObject:event afterDelay:0]; return;
        case KnobTable:  holding = NO; [self performSelector:@selector(showTables:) withObject:event afterDelay:0]; return;
        case KnobRemove: holding = NO; [self removeMidi:chosen - ROUTE_MIDI]; return;
        case KnobTest:   holding = NO; [kssMidi test:chosen - ROUTE_MIDI]; return;
        case KnobBend:   sound->bend = !sound->bend; break;
        case KnobLevel:  sound->follow = !sound->follow; break;
        case KnobChannel:
        {
            Midi *m = &midis[chosen - ROUTE_MIDI];
            m->channel = (m->channel - 1 + held.index + 16) % 16 + 1;
            sendMidi(chosen - ROUTE_MIDI);
            break;
        }
        case KnobToneStep:
        {
            Midi *m = &midis[chosen - ROUTE_MIDI];
            int instrument = [self followed];
            if (instrument > 0)
            {
                Midi now = playing(m, instrument);
                stepProgram(&now, held.index);
                if (!now.program) stepProgram(&now, held.index); // « le son choisi sur l'appareil » n'a pas de sens ici
                m->own[instrument].program = (uint8_t)now.program;
                m->own[instrument].bank = (int16_t)now.bank;
                break;
            }
            stepProgram(m, held.index);
            sendMidi(chosen - ROUTE_MIDI);
            break;
        }
        case KnobVolume: break;
        case KnobProgram: holding = NO; [self performSelector:@selector(showPrograms:) withObject:event afterDelay:0]; return;
        case KnobStep:
        {
            int now = programOf(chosen);
            sound->program = (uint8_t)(now ? (now - 1 + held.index + 128) % 128 + 1 : 1);
            sound->custom = 1;
            break;
        }
        case KnobLoop:
        case KnobNote:
        {
            const ROUTE_SAMPLE *s = sound->sample;
            if (held.kind == KnobLoop) setSample(chosen, s->data, s->length, s->hz, s->loop < s->length ? s->length : 0);
            else setSample(chosen, s->data, s->length, s->hz * exp2f(held.index / 12.0f), s->loop);
            break;
        }
    }
    if (holding) [self turn:p];
    applySetup();
    [self setNeedsDisplay:YES];
}

// La souris tient un curseur, dessine une onde ou déplace le début d'une boucle
- (void)turn:(NSPoint)p
{
    ROUTE_SOUND *sound = &setup.sound[chosen];
    NSRect r = held.rect;
    if (held.kind == KnobWave)
    {
        // Un geste rapide saute des colonnes : on relie les deux points
        int from = within((int)floor((lastDraw.x - NSMinX(r)) / 8), 0, 31), to = within((int)floor((p.x - NSMinX(r)) / 8), 0, 31);
        for (int i = from; ; i += from < to ? 1 : -1)
        {
            CGFloat t = from == to ? 1 : (CGFloat)(i - from) / (to - from), y = lastDraw.y + (p.y - lastDraw.y) * t;
            sound->wave[i] = (int8_t)within((int)lround((NSMidY(r) - y) / (r.size.height / 2) * 128), -128, 127);
            if (i == to) break;
        }
        lastDraw = p;
    }
    else if (held.kind == KnobSample)
    {
        const ROUTE_SAMPLE *s = sound->sample;
        CGFloat at = (p.x - NSMinX(r)) / r.size.width;
        setSample(chosen, s->data, s->length, s->hz, (UInt32)(MAX(0, MIN(0.995, at)) * s->length));
    }
    else if (held.kind == KnobVolume || held.kind == KnobCents || held.kind == KnobFeedback || (held.kind == KnobOperator && held.index % 16 < OpAM))
    {
        CGFloat name = [self nameWidth:held.kind], wide = r.size.width - name - 24;
        int value = within((int)lround(held.low + (p.x - NSMinX(r) - name) / wide * (held.high - held.low)), held.low, held.high);
        if (held.kind == KnobCents) sound->cents = (int8_t)(abs(value) < 4 ? 0 : value); // zéro se retrouve facilement
        else if (held.kind == KnobFeedback) sound->feedback = (uint8_t)value;
        else if (held.kind == KnobVolume)
        {
            Midi *m = &midis[chosen - ROUTE_MIDI];
            if (m->volume != value) { m->volume = value; sendMidi(chosen - ROUTE_MIDI); }
        }
        else
        {
            int field = held.index % 16;
            // Le niveau se lit à l'endroit : à droite, c'est plus fort
            *operatorValue(&sound->op[held.index / 16], field) = (uint8_t)(field == OpLevel ? held.high - value : value);
        }
    }
    else return;
    applySetup();
    [self setNeedsDisplay:YES];
}

- (CGFloat)nameWidth:(KnobKind)kind { return kind == KnobCents || kind == KnobVolume ? 66 : kind == KnobFeedback ? 64 : 36; }

- (void)tellProblem:(NSString *)message
{
    [darkAlert runWithTitle:L(@"The sample was not loaded") message:message notes:nil buttons:[NSArray arrayWithObject:L(@"OK")]];
}

- (void)loadFile
{
    int track = chosen;
    if (!isWave(track)) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setAllowedFileTypes:[soundTypes() arrayByAddingObject:@"zip"]];
    if (runPanel(panel, @"folderSamples") == NSModalResponseOK)
    {
        NSString *path = [[panel URL] path];
        [[self window] makeKeyAndOrderFront:nil];
        if ([KSSArchive isArchive:path]) { [self openZip:path]; return; }
        if (loadSample(track, path, 0, -1)) { applySetup(); saveSetup(); }
        else [self tellProblem:L(@"KSS-X can't read this sound file.")];
        [self setNeedsDisplay:YES];
    }
    [[self window] makeKeyAndOrderFront:nil];
}

#pragma mark Un zip de samples

// On prend tout de suite le premier son : la liste apparaît sous lui, et un clic en choisit un autre
- (void)openZip:(NSString *)zip
{
    NSArray *sounds = soundsInZip(zip);
    if ([sounds count] == 0) { [self tellProblem:L(@"There is no sound in this .zip file.")]; return; }
    listTop = 0;
    setOpenedZip(zip);
    [self takePlace:[sounds objectAtIndex:0]];
}

- (void)takePlace:(NSString *)place
{
    if (!isWave(chosen)) return;
    if (loadFromZip(chosen, place)) { applySetup(); saveSetup(); }
    else [self tellProblem:L(@"KSS-X can't read this sound file.")];
    [self setNeedsDisplay:YES];
}

- (BOOL)findList:(NSRect *)rect
{
    Knob knobs[MOST_KNOBS];
    int count = listKnobs(chosen, knobs);
    for (int i = 0; i < count; i++) if (knobs[i].kind == KnobList) { *rect = knobs[i].rect; return YES; }
    return NO;
}

- (void)scrollList:(CGFloat)to in:(NSRect)r
{
    int rows = (int)[zipRows() count], room = (int)(r.size.height / kRowH);
    listTop = MAX(0, MIN(to, rows - room));
}

- (void)pressList:(NSPoint)p
{
    NSArray *rows = zipRows();
    int row = (int)floor((p.y - NSMinY(held.rect)) / kRowH) + (int)listTop;
    if (row < 0 || row >= (int)[rows count]) return;
    NSString *place = [[rows objectAtIndex:row] objectForKey:@"place"];
    if (place) [self takePlace:place]; // sinon, c'est le nom d'un dossier
}

- (void)scrollWheel:(NSEvent *)event
{
    NSRect r;
    if (![self findList:&r] || !NSPointInRect([self convertPoint:[event locationInWindow] fromView:nil], r)) return;
    CGFloat by = [event scrollingDeltaY];
    [self scrollList:listTop - ([event hasPreciseScrollingDeltas] ? by / kRowH : by * 2) in:r];
    [self setNeedsDisplay:YES];
}

- (void)drawList:(NSRect)r
{
    // Rien en rose si la piste joue autre chose : un instrument de la ROM, ou son son d'origine
    NSString *now = modeOf(chosen) == SoundCustom && !programOf(chosen) ? zipPlaces[chosen - ROUTE_WAVE] : nil;
    NSArray *rows = zipRows();
    int room = (int)(r.size.height / kRowH), count = (int)[rows count], color = kBanks[BankWave].color;
    
    // Le son choisi avec les flèches, ou celui d'une autre piste, reste en vue
    if (![now isEqualToString:listedNow])
    {
        [listedNow release];
        listedNow = [now copy];
        for (int i = 0; i < count; i++)
            if ([[[rows objectAtIndex:i] objectForKey:@"place"] isEqualToString:now])
            {
                if (i < (int)listTop + 1) listTop = i - 1; // avec le nom du dossier, si c'est le premier
                else if (i >= (int)listTop + room) listTop = i - room + 1;
            }
    }
    [self scrollList:listTop in:r];
    
    fillRound(NSInsetRect(r, -1, -1), 5, rgb(0x0d0f12, 1));
    for (int i = 0; i < room && i + (int)listTop < count; i++)
    {
        NSDictionary *row = [rows objectAtIndex:i + (int)listTop];
        NSString *place = [row objectForKey:@"place"];
        NSRect line = NSMakeRect(NSMinX(r), NSMinY(r) + i * kRowH, r.size.width - 8, kRowH);
        BOOL lit = [place isEqualToString:now];
        if (lit) fillRound(NSInsetRect(line, 1, 1), 4, rgb(color, 1));
        drawText(shorten([row objectForKey:@"title"], 11, line.size.width - 26), NSMinX(line) + (place ? 16 : 7), NSMidY(line), 0, 11, !place || lit,
                 rgb(lit ? 0x101214 : place ? 0xc3c8d0 : color, 1));
    }
    if (count > room)
    {
        CGFloat high = r.size.height - 6, bar = MAX(16, high * room / count);
        fillRound(NSMakeRect(NSMaxX(r) - 6, NSMinY(r) + 3 + (high - bar) * listTop / (count - room), 3, bar), 1.5, rgb(0x5a626e, 1));
    }
}

// Le sample d'avant ou d'après, sans passer par la liste : on les essaie pendant que le morceau joue
- (void)stepInZip:(int)step
{
    setOpenedZip(openedZip);
    NSArray *sounds = zipRows() ? soundsInZip(openedZip) : nil;
    int count = (int)[sounds count];
    if (count == 0) { [self tellProblem:L(@"The .zip file is no longer there.")]; return; }
    NSUInteger now = [sounds indexOfObject:zipPlaces[chosen - ROUTE_WAVE]]; // absent : le sample vient d'un autre zip
    [self takePlace:[sounds objectAtIndex:now == NSNotFound ? 0 : ((int)now + step + count) % count]];
}

- (void)showSamples:(NSEvent *)event
{
    uint8_t used[512] = { 0 };
    if (![bayEngine fileOpen] || [bayEngine patchSamples:used] == 0)
    {
        [darkAlert runWithTitle:L(@"No sample in this song") message:L(@"Play a MoonSound song first: the samples it has played will be listed here.")
                          notes:nil buttons:[NSArray arrayWithObject:L(@"OK")]];
        return;
    }
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    for (int i = 0; i < 512; i++)
    {
        if (!used[i]) continue;
        int loop, length = (int)[[bayEngine patchSample:i loop:&loop] length] / 2;
        NSString *title = [NSString stringWithFormat:@"%@ %d    %.2f s", i < 384 ? @"ROM" : @"RAM", i < 384 ? i : i - 384, length / kSampleRate];
        NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:title action:@selector(grabSample:) keyEquivalent:@""] autorelease];
        [item setTarget:self];
        [item setTag:i];
        [menu addItem:item];
    }
    [NSMenu popUpContextMenu:menu withEvent:event forView:self];
}

// Un clic sur « + », ou sur le nom d'un appareil. Pour un nouveau, on choisit aussi son canal
- (void)showDevices:(NSEvent *)event
{
    BOOL adding = chosen < ROUTE_MIDI;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    for (NSDictionary *device in [kssMidi devices])
    {
        BOOL ours = [[device objectForKey:@"id"] intValue] == 0;
        NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:ours ? L(@"KSS-X (for other applications)") : [device objectForKey:@"name"]
                                                       action:adding ? NULL : @selector(chooseDevice:) keyEquivalent:@""] autorelease];
        [item setTarget:self];
        [item setRepresentedObject:device];
        [menu addItem:item];
        if (adding)
        {
            NSMenu *channels = [[[NSMenu alloc] initWithTitle:@""] autorelease];
            for (int c = 1; c <= 16; c++)
            {
                NSMenuItem *one = [[[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:L(@"Channel %d"), c]
                                                              action:@selector(addDevice:) keyEquivalent:@""] autorelease];
                [one setTarget:self];
                [one setTag:c];
                [one setRepresentedObject:device];
                [channels addItem:one];
            }
            [menu setSubmenu:channels forItem:item];
        }
        else if ([[device objectForKey:@"id"] intValue] == midis[chosen - ROUTE_MIDI].identifier) [item setState:NSControlStateValueOn];
    }
    if ([menu numberOfItems] == 0) return;
    [NSMenu popUpContextMenu:menu withEvent:event forView:self];
}

- (void)addDevice:(NSMenuItem *)item
{
    NSDictionary *device = [item representedObject];
    for (int i = 0; i < ROUTE_MIDIS; i++)
    {
        if (midis[i].used) continue;
        Midi *m = &midis[i];
        m->used = YES;
        m->identifier = [[device objectForKey:@"id"] intValue];
        m->name = [[device objectForKey:@"name"] copy];
        m->channel = (int)[item tag];
        m->program = 0;
        m->bank = -1;
        m->volume = 100;
        memset(&setup.sound[ROUTE_MIDI + i], 0, sizeof(ROUTE_SOUND));
        setup.sound[ROUTE_MIDI + i].bend = 1;
        sendMidi(i);
        chosen = ROUTE_MIDI + i;
        break;
    }
    [self midiChanged];
}

- (void)chooseDevice:(NSMenuItem *)item
{
    if (chosen < ROUTE_MIDI) return;
    NSDictionary *device = [item representedObject];
    Midi *m = &midis[chosen - ROUTE_MIDI];
    [m->name release];
    m->name = [[device objectForKey:@"name"] copy];
    m->identifier = [[device objectForKey:@"id"] intValue];
    sendMidi(chosen - ROUTE_MIDI);
    [self midiChanged];
}

- (void)removeMidi:(int)place
{
    int from = sourceOf(ROUTE_MIDI + place);
    if (from >= 0) setup.to[from] = -1;
    // UNDO ne doit pas rebrancher un appareil retiré
    for (int i = 0; i < ROUTE_TRACKS; i++) if (removed[i] == ROUTE_MIDI + place) removed[i] = -1;
    midis[place].used = NO;
    sendMidi(place);
    [midis[place].name release];
    midis[place].name = nil;
    [midis[place].table release];
    midis[place].table = nil;
    chosen = hovered = hinted = -1;
    [self midiChanged];
}

- (void)midiChanged
{
    applySetup();
    saveSetup();
    [self fitWindow];
    [self setNeedsDisplay:YES];
}

// Le haut de la fenêtre reste en place
- (void)fitWindow
{
    NSWindow *window = [self window];
    NSRect old = [window frame], frame = [window frameRectForContentRect:NSMakeRect(0, 0, kViewW, viewHeight())];
    frame.origin = NSMakePoint(old.origin.x, NSMaxY(old) - frame.size.height);
    if (!NSEqualRects(old, frame)) [window setFrame:frame display:YES];
}

// L'instrument de l'OPLL que l'appareil suit en ce moment (1-15), 0 s'il ne suit rien
- (int)followed
{
    int nearest = 0;
    if (chosen < ROUTE_MIDI || modeOf(chosen) != SoundFollow) return 0;
    return [bayEngine patchInstrument:sourceOf(chosen) sound:NULL nearest:&nearest] >= 0 ? nearest : 0;
}

// SUIVRE : la correspondance entière, un sous-menu par instrument de l'OPLL. Il se remplit quand on l'ouvre
- (void)showLikes:(NSEvent *)event
{
    const Midi *m = &midis[chosen - ROUTE_MIDI];
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    int now = [self followed];
    for (int i = 1; i < 16; i++)
    {
        Midi like = playing(m, i);
        NSString *title = [NSString stringWithFormat:@"%@  \u2192  %@", L(kFmNames[i]), like.program ? soundOf(&like) : @"\u2013"];
        NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:title action:NULL keyEquivalent:@""] autorelease];
        NSMenu *sounds = [[[NSMenu alloc] initWithTitle:[NSString stringWithFormat:@"%d", i]] autorelease];
        [sounds setDelegate:self];
        if (i == now) [item setState:NSControlStateValueOn];
        [menu addItem:item];
        [menu setSubmenu:sounds forItem:item];
    }
    [NSMenu popUpContextMenu:menu withEvent:event forView:self];
}

- (void)menuNeedsUpdate:(NSMenu *)menu
{
    int instrument = [[menu title] intValue];
    if ([menu numberOfItems] || instrument < 1 || instrument > 15 || chosen < ROUTE_MIDI) return;
    const Midi *m = &midis[chosen - ROUTE_MIDI];
    Midi like = *m;
    ROUTE_MIDI_SOUND automatic = soundLike(m, instrument, YES);
    like.program = automatic.program;
    like.bank = automatic.bank;
    NSString *title = like.program ? [NSString stringWithFormat:@"%@ : %@", L(@"AUTO"), soundOf(&like)] : L(@"AUTO");
    NSMenuItem *item = [self add:title action:@selector(chooseProgram:) object:nil to:menu];
    [item setTag:instrument * 1000];
    if (!m->own[instrument].program) [item setState:NSControlStateValueOn];
    [menu addItem:[NSMenuItem separatorItem]];
    like = playing(m, instrument);
    [self addSoundsOf:&like instrument:instrument to:menu];
}

- (void)showPrograms:(NSEvent *)event
{
    if (chosen >= ROUTE_MIDI && modeOf(chosen) == SoundFollow) { [self showLikes:event]; return; }
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    int now = chosen >= ROUTE_MIDI ? midis[chosen - ROUTE_MIDI].program : programOf(chosen);
    if (chosen >= ROUTE_MIDI)
    {
        NSMenuItem *none = [[[NSMenuItem alloc] initWithTitle:L(@"Sound chosen on the instrument") action:@selector(chooseProgram:) keyEquivalent:@""] autorelease];
        [none setTarget:self];
        if (now == 0) [none setState:NSControlStateValueOn];
        [menu addItem:none];
        [menu addItem:[NSMenuItem separatorItem]];
    }
    Midi rom = { .program = now, .bank = -1 };
    [self addSoundsOf:chosen >= ROUTE_MIDI ? &midis[chosen - ROUTE_MIDI] : &rom instrument:0 to:menu];
    [NSMenu popUpContextMenu:menu withEvent:event forView:self];
}

// Tous les sons, par famille. instrument : celui de l'OPLL qu'on remplace, ou 0
- (void)addSoundsOf:(const Midi *)m instrument:(int)instrument to:(NSMenu *)menu
{
    const int now = m->program;
    NSArray *table = tableOf(m);
    if (table) [self addTable:table sound:m instrument:instrument to:menu];
    else for (int f = 0; f < 16; f++)
    {
        NSMenu *family = [[[NSMenu alloc] initWithTitle:@""] autorelease];
        for (int i = f * 8; i < f * 8 + 8; i++)
        {
            NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"%d  %s", i + 1, kPrograms[i]]
                                                           action:@selector(chooseProgram:) keyEquivalent:@""] autorelease];
            [item setTarget:self];
            [item setTag:instrument * 1000 + i + 1];
            if (i + 1 == now) [item setState:NSControlStateValueOn];
            [family addItem:item];
        }
        NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:[NSString stringWithUTF8String:kFamilies[f]] action:NULL keyEquivalent:@""] autorelease];
        if ((now - 1) / 8 == f && now) [item setState:NSControlStateValueOn];
        [menu addItem:item];
        [menu setSubmenu:family forItem:item];
    }
}

// Un sous-menu par groupe. Sans groupes, on coupe tous les 16 sons
- (void)addTable:(NSArray *)table sound:(const Midi *)m instrument:(int)instrument to:(NSMenu *)menu
{
    NSUInteger count = [table count];
    BOOL grouped = NO;
    for (NSDictionary *one in table) if ([one objectForKey:@"group"]) grouped = YES;
    for (NSUInteger start = 0, end; start < count; start = end)
    {
        NSString *group = [[table objectAtIndex:start] objectForKey:@"group"], *title;
        for (end = start + 1; end < count; end++)
        {
            NSString *other = [[table objectAtIndex:end] objectForKey:@"group"];
            if (grouped ? other != group && ![other isEqualToString:group] : end - start == 16) break;
        }
        if (group) title = group;
        else title = [NSString stringWithFormat:@"%@ \u2013 %@", [[table objectAtIndex:start] objectForKey:@"name"], [[table objectAtIndex:end - 1] objectForKey:@"name"]];
        
        NSMenu *part = [[[NSMenu alloc] initWithTitle:@""] autorelease];
        NSMenuItem *parent = [[[NSMenuItem alloc] initWithTitle:title action:NULL keyEquivalent:@""] autorelease];
        for (NSUInteger i = start; i < end; i++)
        {
            NSDictionary *one = [table objectAtIndex:i];
            NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"%@  %@", [one objectForKey:@"program"], [one objectForKey:@"name"]]
                                                           action:@selector(chooseProgram:) keyEquivalent:@""] autorelease];
            [item setTarget:self];
            [item setTag:instrument * 1000 + [[one objectForKey:@"program"] intValue]];
            [item setRepresentedObject:one];
            if (m->program && isSound(one, m)) { [item setState:NSControlStateValueOn]; [parent setState:NSControlStateValueOn]; }
            [part addItem:item];
        }
        [menu addItem:parent];
        [menu setSubmenu:part forItem:parent];
    }
}

- (NSMenuItem *)add:(NSString *)title action:(SEL)action object:(id)object to:(NSMenu *)menu
{
    NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""] autorelease];
    [item setTarget:self];
    [item setRepresentedObject:object];
    [menu addItem:item];
    return item;
}

// Les tables d'instruments
- (void)showTables:(NSEvent *)event
{
    if (chosen < ROUTE_MIDI) return;
    const Midi *m = &midis[chosen - ROUTE_MIDI];
    BOOL own = tableOf(m) != nil;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    if (!own) [[self add:@"General MIDI" action:@selector(chooseTable:) object:nil to:menu] setState:NSControlStateValueOn];
    else [self add:@"General MIDI" action:@selector(chooseTable:) object:nil to:menu];
    for (NSString *name in [midiNames names])
    {
        NSMenuItem *item = [self add:name action:@selector(chooseTable:) object:name to:menu];
        if (own && [name isEqualToString:m->table]) [item setState:NSControlStateValueOn];
    }
    [menu addItem:[NSMenuItem separatorItem]];
    [self add:L(@"Load a Table\u2026") action:@selector(loadTable:) object:nil to:menu];
    if (own) [self add:[NSString stringWithFormat:L(@"Remove %@"), m->table] action:@selector(forgetTable:) object:m->table to:menu];
    [NSMenu popUpContextMenu:menu withEvent:event forView:self];
}

- (void)chooseTable:(NSMenuItem *)item
{
    if (chosen < ROUTE_MIDI) return;
    setTable(&midis[chosen - ROUTE_MIDI], [item representedObject]);
    sendMidi(chosen - ROUTE_MIDI);
    applySetup();
    saveSetup();
    [self setNeedsDisplay:YES];
}

- (void)loadTable:(NSMenuItem *)item
{
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:L(@"Load a Table\u2026")];
    [panel setAllowedFileTypes:[midiNames fileTypes]];
    if (runPanel(panel, @"folderInstruments") == NSModalResponseOK) [self openTable:[[panel URL] path]];
    [[self window] makeKeyAndOrderFront:nil];
}

- (void)openTable:(NSString *)path
{
    NSArray *tables = [midiNames tablesInFile:path];
    if ([tables count] == 0)
    {
        [darkAlert runWithTitle:L(@"The table was not loaded") message:L(@"KSS-X found no list of sounds in this file.") notes:nil
                        buttons:[NSArray arrayWithObject:L(@"OK")]];
        return;
    }
    if ([tables count] == 1) { [self takeTable:[tables objectAtIndex:0]]; return; }
    
    // Un fichier .ins peut décrire plusieurs appareils : on choisit le sien
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    for (NSDictionary *one in tables) [self add:[one objectForKey:@"name"] action:@selector(pickTable:) object:one to:menu];
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(kSideX + 103, kSideY + 131) inView:self];
}

- (void)pickTable:(NSMenuItem *)item { [self takeTable:[item representedObject]]; }

- (void)takeTable:(NSDictionary *)table
{
    if (chosen < ROUTE_MIDI) return;
    NSString *name = [midiNames keep:[table objectForKey:@"sounds"] as:[table objectForKey:@"name"]];
    if (!name)
    {
        [darkAlert runWithTitle:L(@"The table was not loaded") message:L(@"KSS-X can't write in this folder.") notes:nil
                        buttons:[NSArray arrayWithObject:L(@"OK")]];
        return;
    }
    setTable(&midis[chosen - ROUTE_MIDI], name);
    sendMidi(chosen - ROUTE_MIDI);
    applySetup();
    saveSetup();
    [self setNeedsDisplay:YES];
}

// Les autres appareils qui s'en servaient reviennent aussi au General MIDI
- (void)forgetTable:(NSMenuItem *)item
{
    NSString *name = [[[item representedObject] retain] autorelease];
    [midiNames forget:name];
    for (int i = 0; i < ROUTE_MIDIS; i++)
        if (midis[i].used && [midis[i].table isEqualToString:name]) { setTable(&midis[i], nil); sendMidi(i); }
    applySetup();
    saveSetup();
    [self setNeedsDisplay:YES];
}

- (void)chooseProgram:(NSMenuItem *)item
{
    if (chosen >= ROUTE_MIDI)
    {
        NSNumber *bank = [[item representedObject] objectForKey:@"bank"];
        int instrument = (int)[item tag] / 1000;
        if (instrument > 0 && instrument < 16)
        {
            ROUTE_MIDI_SOUND own = { (uint8_t)([item tag] % 1000), (int16_t)(bank ? [bank intValue] : -1) };
            midis[chosen - ROUTE_MIDI].own[instrument] = own;
            applySetup();
            saveSetup();
            [self setNeedsDisplay:YES];
            return;
        }
        midis[chosen - ROUTE_MIDI].bank = bank ? [bank intValue] : -1;
        midis[chosen - ROUTE_MIDI].program = (int)[item tag];
        sendMidi(chosen - ROUTE_MIDI);
        saveSetup();
        [self setNeedsDisplay:YES];
        return;
    }
    setup.sound[chosen].program = (uint8_t)[item tag];
    setup.sound[chosen].custom = 1;
    applySetup();
    saveSetup();
    [self setNeedsDisplay:YES];
}

- (void)grabSample:(NSMenuItem *)item
{
    int number = (int)[item tag], loop = 0;
    NSData *data = [bayEngine patchSample:number loop:&loop];
    NSString *name = [NSString stringWithFormat:@"%@ %@ %d", [bayEngine patchSongName], number < 384 ? @"ROM" : @"RAM", number < 384 ? number : number - 384];
    NSString *path = keepSample(data, name);
    int length = (int)[data length] / 2;
    // Une boucle d'un ou deux échantillons ne fait que tenir le silence de la fin
    if (path && loadSample(chosen, path, 0, loop < length - 4 ? loop : -1)) { applySetup(); saveSetup(); }
    else [self tellProblem:L(@"KSS-X can't write in this folder.")];
    [self setNeedsDisplay:YES];
}

- (NSString *)hint
{
    Knob knobs[MOST_KNOBS];
    if (hinted >= listKnobs(chosen, knobs)) return nil;
    const Knob *k = &knobs[hinted];
    switch (k->kind)
    {
        case KnobSong:     return chosen < ROUTE_WAVE ? L(@"The sound this song gives to the track.") : L(@"A ready-made sound, different on each track.");
        case KnobProgram:
        case KnobStep:     return L(@"The 128 instruments of the MoonSound ROM.");
        case KnobFollow:   if (chosen >= ROUTE_MIDI) return L(@"The sound changes with the instruments of the song.");
                           return L(@"The instrument of the source track, even when it changes during the song.");
        case KnobCustom:   return L(@"Your own sound, kept for all songs.");
        case KnobWave:     return L(@"Draw the waveform with the mouse.");
        case KnobGrab:     return L(@"Takes a sample from the MoonSound song that is playing.");
        case KnobList:
        case KnobOther:    return L(@"The other samples of the .zip file.");
        case KnobSample:   return L(@"Click to set the start of the loop.");
        case KnobNote:     return L(@"The note recorded in the sample. Change it if the melody is out of tune.");
        case KnobTable:    return L(@"The names of the sounds. KSS-X reads .midnam, .ins and .txt files.");
        case KnobTone:
        case KnobToneStep: return chosen >= ROUTE_MIDI && tableOf(&midis[chosen - ROUTE_MIDI]) ? L(@"The sound asked of the instrument.") : L(@"The sound asked of the instrument. The names are those of General MIDI.");
        case KnobVolume:   return L(@"The volume of the instrument, next to the sound of KSS-X.");
        case KnobBend:     return L(@"Sends vibratos and slides. Turn it off if the instrument sounds out of tune.");
        case KnobLevel:    return L(@"The volume follows the song all along the note. Good for strings and organs.");
        case KnobTest:     return L(@"Plays a note on the instrument.");
        case KnobCents:    return L(@"Fine tuning, in hundredths of a semitone. Double-click for zero.");
        case KnobFeedback: return L(@"Feedback: the modulator modulates itself, from soft to noisy.");
        case KnobAdditive: return L(@"Both operators are heard side by side, like organ pipes.");
        case KnobOperator:
            switch (k->index % 16)
            {
                case OpMult:  return L(@"Multiple: the pitch of the operator, compared with the note.");
                case OpLevel: return k->index < 16 ? L(@"Level of the modulator: the higher, the brighter the sound.") : L(@"Level of the carrier.");
                case OpAR:    return L(@"Attack: 15 is immediate, 1 is very slow.");
                case OpDR:    return L(@"Decay: how fast the sound falls after the attack.");
                case OpSL:    return L(@"Sustain level: where the decay stops. 0 is the loudest.");
                case OpRR:    return L(@"Release: how fast the sound dies away.");
                case OpKSL:   return L(@"High notes are softer.");
                case OpWave:  return L(@"The waveform of the operator. 0 is a sine.");
                case OpAM:    return L(@"Tremolo: the volume trembles.");
                case OpVIB:   return L(@"Vibrato: the pitch trembles.");
                case OpSUS:   return L(@"The sound holds as long as the note.");
                case OpKSR:   return L(@"High notes are shorter.");
            }
            return nil;
        default: return nil;
    }
}

- (void)drawWave:(NSRect)r
{
    int8_t wave[32];
    const ROUTE_SOUND *sound = &setup.sound[chosen];
    if (sound->custom) memcpy(wave, sound->wave, 32);
    else [bayEngine patchWave:wave channel:chosen - ROUTE_SCC];
    
    fillRound(NSInsetRect(r, -3, -3), 5, rgb(0x0d0f12, 1));
    [rgb(0xffffff, 0.06) set];
    for (int i = 4; i < 32; i += 4) NSRectFillUsingOperation(NSMakeRect(NSMinX(r) + i * 8, NSMinY(r), 1, r.size.height), NSCompositingOperationSourceOver);
    [rgb(0xffffff, 0.22) set];
    NSRectFillUsingOperation(NSMakeRect(NSMinX(r), NSMidY(r), r.size.width, 1), NSCompositingOperationSourceOver);
    int color = sound->custom ? kBanks[BankSCC].color : 0x7b838e;
    for (int i = 0; i < 32; i++)
    {
        CGFloat x = NSMinX(r) + i * 8, y = NSMidY(r) - wave[i] / 128.0 * r.size.height / 2;
        [rgb(color, 0.3) set];
        NSRectFillUsingOperation(NSMakeRect(x + 1, MIN(y, NSMidY(r)), 7, fabs(y - NSMidY(r))), NSCompositingOperationSourceOver);
        [rgb(color, 1) set];
        NSRectFill(NSMakeRect(x + 1, y - 1.5, 7, 3));
    }
}

- (void)drawShape:(int)shape in:(NSRect)r
{
    int8_t wave[32];
    shapeWave(shape, wave);
    fillRound(r, 5, rgb(0x0d0f12, 1));
    fillRound(NSInsetRect(r, 1, 1), 4, rgb(0x31363e, 1));
    NSBezierPath *line = [NSBezierPath bezierPath];
    for (int i = 0; i < 32; i++)
    {
        NSPoint p = NSMakePoint(NSMinX(r) + 9 + i, NSMidY(r) - wave[i] / 128.0 * 8);
        if (i) [line lineToPoint:p]; else [line moveToPoint:p];
    }
    [line setLineWidth:1.5];
    [rgb(0xd6dae0, 1) set];
    [line stroke];
}

- (void)drawSample:(NSRect)r
{
    const ROUTE_SOUND *sound = &setup.sound[chosen];
    const ROUTE_SAMPLE *s = sound->sample;
    fillRound(r, 5, rgb(0x0d0f12, 1));
    int program = programOf(chosen);
    if (isKit(chosen))
    {
        drawText(L(@"Drum kit"), NSMidX(r), NSMidY(r), 0.5, 17, YES, rgb(0xf2f4f7, 1));
        return;
    }
    if (program)
    {
        int tint = modeOf(chosen) ? kBanks[BankWave].color : 0x7b838e;
        drawText([NSString stringWithFormat:@"%d", program], NSMidX(r), NSMinY(r) + 28, 0.5, 11, YES, rgb(tint, 1));
        drawText([NSString stringWithUTF8String:kPrograms[program - 1]], NSMidX(r), NSMidY(r) - 2, 0.5, 17, YES, rgb(0xf2f4f7, 1));
        drawText([NSString stringWithUTF8String:kFamilies[(program - 1) / 8]], NSMidX(r), NSMidY(r) + 24, 0.5, 11, NO, rgb(0x8d95a0, 1));
        return;
    }
    if (!s || modeOf(chosen) != SoundCustom)
    {
        drawText(L(@"A simple sound plays."), NSMidX(r), NSMidY(r), 0.5, 11, NO, rgb(0x8d95a0, 1));
        return;
    }
    int columns = (int)r.size.width - 8, color = sound->custom ? kBanks[BankWave].color : 0x7b838e;
    CGFloat loopX = NSMinX(r) + 4 + (CGFloat)s->loop / s->length * columns;
    BOOL loops = s->loop < s->length;
    if (loops)
    {
        [rgb(color, 0.14) set];
        NSRectFillUsingOperation(NSMakeRect(loopX, NSMinY(r) + 2, NSMaxX(r) - 4 - loopX, r.size.height - 4), NSCompositingOperationSourceOver);
    }
    [rgb(color, 0.9) set];
    for (int c = 0; c < columns; c++)
    {
        UInt32 from = (UInt32)((double)c / columns * s->length), to = (UInt32)((double)(c + 1) / columns * s->length);
        float low = 0, high = 0;
        UInt32 step = MAX(1u, (to - from) / 64); // assez pour l'image
        for (UInt32 i = from; i <= to && i < s->length; i += step) { low = MIN(low, s->data[i]); high = MAX(high, s->data[i]); }
        CGFloat half = r.size.height / 2 - 6;
        NSRectFillUsingOperation(NSMakeRect(NSMinX(r) + 4 + c, NSMidY(r) - high * half, 1, MAX(1, (high - low) * half)), NSCompositingOperationSourceOver);
    }
    if (loops)
    {
        [rgb(0xffffff, 0.9) set];
        NSRectFill(NSMakeRect(round(loopX), NSMinY(r) + 2, 1.5, r.size.height - 4));
    }
    NSString *name = [[samplePaths[chosen - ROUTE_WAVE] lastPathComponent] stringByDeletingPathExtension];
    if (zipPlaces[chosen - ROUTE_WAVE]) // entre deux flèches
    {
        drawText(shorten(name, 11, r.size.width - 70), NSMidX(r), NSMaxY(r) + 15, 0.5, 11, YES, rgb(0xf2f4f7, 1));
        return;
    }
    while ([name length] > 8 && [name sizeWithAttributes:textStyle(11, NO, rgb(0, 1))].width > r.size.width - 60)
        name = [[name substringToIndex:[name length] - 2] stringByAppendingString:@"\u2026"];
    drawText(name, NSMinX(r), NSMaxY(r) + 14, 0, 11, NO, rgb(0xa9b0ba, 1));
    drawText([NSString stringWithFormat:@"%.2f s", s->length / s->rate], NSMaxX(r), NSMaxY(r) + 14, 1, 11, NO, rgb(0x8d95a0, 1));
}

- (void)drawSide
{
    fillRound(NSMakeRect(kSideX, kSideY, kSideW, sideHeight()), 8, rgb(0x23272d, 1));
    if (chosen < 0)
    {
        drawParagraph(L(@"Click a track to adjust the sound it gives to the notes it receives."), NSMakeRect(kSideX + 30, kSideY + 240, kSideW - 60, 80));
        return;
    }
    
    if (isDrums(chosen))
    {
        fillRound(NSMakeRect(kSideX + 9, kSideY + 11, 4, 14), 2, rgb(colorOf(chosen), 1));
        drawText(longNameOf(chosen), kSideX + 20, kSideY + 18, 0, 14, YES, rgb(0xf2f4f7, 1));
        drawParagraph(chosen == ROUTE_NOISE ? L(@"The PSG has no drums, only noise. KSS-X listens to each hit on its three voices and picks the closest drum. MIDI and the MoonSound ROM play them all together, with a real drum kit. The other tracks play one at a time.")
                                            : L(@"The five drums of the OPLL, on a single cable. MIDI and the MoonSound ROM play them all together, with a real drum kit. The other tracks play one at a time."),
                      NSMakeRect(kSideX + 30, kSideY + 200, kSideW - 60, 260));
        return;
    }
    
    ROUTE_SOUND heard;
    const ROUTE_SOUND *sound = &heard;
    const int instrument = [self heard:&heard], mode = modeOf(chosen);
    const CGFloat x = kSideX + 13;
    int color = colorOf(chosen), from = sourceOf(chosen);
    fillRound(NSMakeRect(kSideX + 9, kSideY + 11, 4, 14), 2, rgb(color, 1));
    drawText(chosen >= ROUTE_MIDI ? @"MIDI" : longNameOf(chosen), kSideX + 20, kSideY + 18, 0, 14, YES, rgb(0xf2f4f7, 1));
    if (from >= 0) drawText([@"\u25C2 " stringByAppendingString:longNameOf(from)], kSideX + kSideW - 13, kSideY + 18, 1, 11, YES, rgb(colorOf(from), 1));
    
    Knob knobs[MOST_KNOBS];
    int count = listKnobs(chosen, knobs);
    for (int i = 0; i < count; i++)
    {
        const Knob *k = &knobs[i];
        NSRect r = k->rect;
        BOOL lit = NO;
        NSString *title = nil;
        switch (k->kind)
        {
            case KnobSong:       title = chosen < ROUTE_WAVE ? L(@"SONG|sound") : L(@"AUTO"); lit = mode == SoundSong; break;
            case KnobFollow:     title = L(@"FOLLOW"); lit = mode == SoundFollow; break;
            case KnobCustom:     title = L(@"CUSTOM|sound"); lit = mode == SoundCustom; break;
            case KnobOctave:     title = k->index ? [NSString stringWithFormat:@"%+d", k->index] : @"0"; lit = sound->octave == k->index && !k->off; break;
            case KnobInstrument: title = L(kFmNames[k->index]); lit = mode && instrument == k->index; break;
            case KnobAdditive:   title = L(@"ADDITIVE"); lit = mode && sound->additive; break;
            case KnobDevice:     title = shorten(midis[chosen - ROUTE_MIDI].name, 10, r.size.width - 20); break;
            case KnobChannel:    title = k->index < 0 ? @"\u2212" : @"+"; break;
            case KnobToneStep:   title = k->index < 0 ? @"\u25C2" : @"\u25B8"; break;
            case KnobTone:
            {
                const Midi here = playing(&midis[chosen - ROUTE_MIDI], [self followed]), *m = &here;
                title = m->program ? shorten(soundOf(m), 10, r.size.width - 12) : L(@"INSTRUMENT");
                lit = m->program > 0;
                break;
            }
            case KnobTable:
            {
                const Midi *m = &midis[chosen - ROUTE_MIDI];
                title = shorten([(tableOf(m) ? m->table : @"General MIDI") stringByAppendingString:@" \u25BE"], 10, r.size.width - 12);
                break;
            }
            case KnobBend:       title = L(@"PITCH"); lit = sound->bend && !k->off; break;
            case KnobLevel:      title = L(@"DYNAMICS"); lit = sound->follow && !k->off; break;
            case KnobTest:       title = L(@"TEST"); break;
            case KnobRemove:     title = L(@"REMOVE"); break;
            case KnobVolume:
                drawSlider(r, L(@"VOLUME"), [self nameWidth:k->kind], [NSString stringWithFormat:@"%d", midis[chosen - ROUTE_MIDI].volume],
                           midis[chosen - ROUTE_MIDI].volume / 127.0f, 0, color, NO);
                break;
            case KnobProgram:    title = L(@"INSTRUMENT"); lit = mode && programOf(chosen) && !isKit(chosen); break;
            case KnobStep:       title = k->index < 0 ? @"\u25C2" : @"\u25B8"; break;
            case KnobOther:      title = k->index < 0 ? @"\u25C2" : @"\u25B8"; break;
            case KnobList:       [self drawList:r]; break;
            case KnobLoad:       title = L(@"LOAD A FILE"); break;
            case KnobGrab:       title = L(@"FROM THE SONG"); break;
            case KnobLoop:       title = L(@"LOOP"); lit = sound->sample && sound->sample->loop < sound->sample->length; break;
            case KnobNote:       title = k->index < 0 ? @"\u2212" : @"+"; break;
            case KnobWave:       [self drawWave:r]; break;
            case KnobShape:      [self drawShape:k->index in:r]; break;
            case KnobSample:     [self drawSample:r]; break;
            case KnobCents:
                drawSlider(r, L(@"DETUNE"), [self nameWidth:k->kind], sound->cents ? [NSString stringWithFormat:@"%+d", sound->cents] : @"0", (sound->cents + 100) / 200.0f, 0.5f, color, k->off);
                break;
            case KnobFeedback:
                drawSlider(r, @"FEEDBACK", [self nameWidth:k->kind], [NSString stringWithFormat:@"%d", sound->feedback], sound->feedback / 7.0f, 0, mode ? color : 0x5a626e, NO);
                break;
            case KnobOperator:
            {
                int field = k->index % 16, value = *operatorValue(&sound->op[k->index / 16], field);
                NSString *name = [NSString stringWithUTF8String:kOpNames[field]];
                if (field >= OpAM) { title = name; lit = mode && value; break; }
                if (field == OpLevel) value = k->high - value;
                if (value > k->high) value = k->high;
                drawSlider(r, name, [self nameWidth:k->kind], [NSString stringWithFormat:@"%d", value], (float)value / k->high, 0, mode ? color : 0x5a626e, k->off);
                break;
            }
        }
        if (!title) continue;
        BOOL small = k->kind == KnobInstrument || k->kind == KnobOperator;
        fillRound(r, 5, rgb(0x0d0f12, 1));
        fillRound(NSInsetRect(r, 1, 1), 4, rgb(lit ? color : k->off ? 0x282c33 : 0x31363e, 1));
        drawText(title, NSMidX(r), NSMidY(r), 0.5, small ? 9 : 10, YES, rgb(lit ? 0x101214 : k->off ? 0x5a626e : 0xa9b0ba, 1));
    }
    
    // Les titres
    CGFloat y = kSideY + sideHeight() - 84;
    [rgb(0x15181c, 1) set];
    NSRectFill(NSMakeRect(x, y - 14, kSideW - 26, 1));
    drawText(L(@"OCTAVE"), x, y + 11, 0, 9, YES, rgb(0x8d95a0, 1));
    if (isFm(chosen))
    {
        drawText(L(@"MODULATOR"), x, kSideY + 38 + 34 + 108, 0, 10, YES, rgb(0xf2f4f7, 1));
        drawText(L(@"CARRIER"), x + (kSideW - 26) / 2 + 4, kSideY + 38 + 34 + 108, 0, 10, YES, rgb(0xf2f4f7, 1));
    }
    if (chosen >= ROUTE_WAVE && mode == SoundCustom && sound->sample && !programOf(chosen))
        drawText(noteName(sound->sample->hz), kSideX + kSideW - 13 - 64, kSideY + 38 + 34 + ([bayEngine patchHasRom] ? 184 : 152) + 38 + 12, 0.5, 12, YES, rgb(0xf2f4f7, 1));
    if (chosen >= ROUTE_MIDI)
    {
        const Midi *m = &midis[chosen - ROUTE_MIDI];
        drawText(L(@"CHANNEL"), x, kSideY + 38 + 52, 0, 9, YES, rgb(0x8d95a0, 1));
        drawText([NSString stringWithFormat:@"%d", m->channel], kSideX + kSideW - 13 - 52, kSideY + 38 + 52, 0.5, 13, YES, rgb(0xf2f4f7, 1));
        drawText(L(@"SOUND"), x, kSideY + 38 + 83, 0, 9, YES, rgb(0x8d95a0, 1));
        NSRect note = NSMakeRect(kSideX + 24, kSideY + 38 + 268, kSideW - 48, 100);
        if (isMissing(chosen)) drawParagraph(L(@"This instrument is not connected: the track plugged here keeps its own sound."), note);
        else if (from >= 0 && isDrums(from) && m->channel != 10) drawParagraph(L(@"Drums are usually on channel 10."), note);
        else if (m->identifier == 0) drawParagraph(L(@"In Logic or GarageBand, KSS-X appears as a MIDI input."), note);
    }
    if (chosen < ROUTE_SCC && (from < 0 || !isDrums(from)))
    {
        drawParagraph(L(@"The PSG only knows the square wave: its octave and its tuning are all there is to adjust."), NSMakeRect(kSideX + 30, kSideY + 200, kSideW - 60, 100));
    }
}

#pragma mark Souris

- (void)mouseMoved:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    int track = [self trackAt:p], knob = [self knobAt:p];
    if (track == hovered && knob == hinted) return;
    hovered = track;
    hinted = knob;
    [self setNeedsDisplay:YES];
}

- (void)mouseExited:(NSEvent *)event
{
    hovered = hinted = -1;
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    dragged = -1;
    moved = NO;
    
    if (NSPointInRect(p, [self bypassRect]))
    {
        bypassed = !bypassed;
        applySetup();
        saveSetup();
        [self setNeedsDisplay:YES];
        return;
    }
    if (NSPointInRect(p, [self clearRect])) { [self clearOrUndo]; return; }
    // Au tour suivant : le clic doit être fini avant d'ouvrir un panneau
    if (NSPointInRect(p, [self openRect])) { [self performSelector:@selector(openPatch) withObject:nil afterDelay:0]; return; }
    if (NSPointInRect(p, [self saveRect])) { [self performSelector:@selector(savePatch) withObject:nil afterDelay:0]; return; }
    
    int knob = [self knobAt:p];
    if (knob >= 0)
    {
        Knob knobs[MOST_KNOBS];
        listKnobs(chosen, knobs);
        held = knobs[knob];
        [self press:p event:event];
        return;
    }
    
    if (NSPointInRect(p, plusRect()))
    {
        chosen = -1; // on en ajoute un
        [self performSelector:@selector(showDevices:) withObject:event afterDelay:0];
        return;
    }
    
    int track = [self trackAt:p];
    if (track < 0) return;
    if ([event clickCount] == 2 || ([event modifierFlags] & NSEventModifierFlagControl)) { [self unplug:track]; return; }
    
    // Prise de gauche : on reprend le câble qui y arrive. Ailleurs : on part de cette piste
    NSPoint jack = inputOf(track);
    int from = sourceOf(track);
    unplugged = from >= 0 && hypot(p.x - jack.x, p.y - jack.y) < 14;
    dragged = unplugged ? from : canSend(track) ? track : -1;
    hand = p;
    chosen = track;
    if (isWave(track) && !zipRows()) { setOpenedZip(openedZip); findZip(); } // son disque est peut-être revenu
    [self setNeedsDisplay:YES];
}

- (void)rightMouseDown:(NSEvent *)event
{
    int track = [self trackAt:[self convertPoint:[event locationInWindow] fromView:nil]];
    if (track >= 0) [self unplug:track];
}

- (void)mouseDragged:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (holding) { [self turn:p]; return; }
    if (dragged < 0) return;
    if (!moved && hypot(p.x - hand.x, p.y - hand.y) < 4) return; // un clic qui tremble
    moved = YES;
    hand = p;
    hovered = [self trackAt:p];
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event
{
    if (holding)
    {
        holding = NO;
        saveSetup(); // une fois le geste fini
        return;
    }
    int from = dragged, to = [self trackAt:[self convertPoint:[event locationInWindow] fromView:nil]];
    dragged = -1;
    if (from >= 0 && moved)
    {
        if (to >= 0 && to != from && canReceive(to)) { if (setup.to[from] != to) [self plug:from into:to]; }
        else if (unplugged) [self unplug:from];
    }
    moved = unplugged = NO;
    [self setNeedsDisplay:YES];
}

#pragma mark Trente fois par seconde

- (void)refresh
{
    if (![bayEngine isRunning]) return; // en pause : l'image se fige
    float *now = late[tick % LEVEL_DELAY];
    BOOL change = NO;
    for (int i = 0; i < ROUTE_TRACKS; i++)
    {
        float hz, before = now[i]; // relevé il y a quatre images
        now[i] = [bayEngine patchLevel:i hz:&hz];
        float level = MAX(before > 0 ? 0.35f + 0.65f * sqrtf(before) : 0, shown[i] - 0.06f);
        if (level != shown[i]) change = YES;
        if (level > 0 && setup.to[i] >= 0) change = YES;
        shown[i] = level;
    }
    for (int kit = 0; kit < 2; kit++)
    {
        float *next = lateDrums[tick % LEVEL_DELAY][kit];
        for (int i = 0; i < ROUTE_DRUMS; i++)
        {
            float level = MAX(next[i] > 0.02f ? 0.35f + 0.65f * sqrtf(next[i]) : 0, drums[kit][i] - 0.09f);
            if (level != drums[kit][i]) change = YES;
            drums[kit][i] = level;
        }
        [bayEngine patchDrums:next of:ROUTE_RHYTHM + kit];
    }
    tick++;
    phase += 0.022f;
    if (phase >= 1) phase -= 1;
    if (chosen >= ROUTE_SCC && setup.sound[chosen].custom != SoundCustom) change = YES; // le son du morceau, ou celui qu'on suit, peut changer
    if (change) [self setNeedsDisplay:YES];
}

#pragma mark Dessin

- (void)drawJack:(NSPoint)p color:(int)color lit:(BOOL)lit
{
    fillCircle(p, 8, rgb(0x0d0f12, 1));
    fillCircle(p, 7, lit ? rgb(color, 1) : rgb(0x4a515c, 1));
    fillCircle(p, 4.6, rgb(0x0d0f12, 1));
}

- (void)drawLevel:(int)track in:(NSRect)bar
{
    CGFloat round = bar.size.height / 2;
    fillRound(bar, round, rgb(0x0d0f12, 1));
    if (shown[track] <= 0.02f) return;
    bar.size.width = MAX(bar.size.height, bar.size.width * MIN(shown[track], 1));
    fillRound(bar, round, rgb(colorOf(track), 1));
}

- (void)drawTile:(int)track
{
    NSRect r = tileRect(track);
    int from = sourceOf(track), color = colorOf(track);
    BOOL sends = targetOf(track) >= 0, target = dragged >= 0 && moved && hovered == track && dragged != track && canReceive(track);
    BOOL silent = sends && from < 0 && !bypassed; // partie ailleurs, et rien n'est venu
    
    // Le bord prend la couleur de ce qu'on y joue
    int edge = target ? 0xffffff : from >= 0 && !bypassed ? colorOf(from) : 0x0d0f12;
    fillRound(NSInsetRect(r, -1.5, -1.5), 7.5, rgb(edge, target ? 0.95 : from >= 0 && !bypassed ? 0.75 : 1));
    fillRound(r, 6, rgb(chosen == track ? 0x3d4a5c : hovered == track ? 0x363c46 : silent ? 0x1c1f24 : 0x2c3138, 1));
    
    if (isDrums(track))
    {
        const BOOL noise = track == ROUTE_NOISE;
        const CGFloat first = noise ? 62 : 82, step = noise ? 28 : 34;
        static const char * const names[ROUTE_DRUMS] = { "BD", "SD", "TOM", "CYM", "HH" };
        drawText(noise ? L(@"NOISE") : L(@"RHYTHM"), NSMinX(r) + 9, NSMidY(r), 0, 10, YES, rgb(silent ? 0x6b7480 : 0xf2f4f7, 1));
        for (int i = 0; i < ROUTE_DRUMS; i++)
        {
            float lit = drums[noise][ROUTE_DRUMS - 1 - i]; // dans l'ordre où on les cite : la grosse caisse d'abord
            NSRect lamp = NSMakeRect(NSMinX(r) + first + i * step, NSMinY(r) + 4, step - 3, 12);
            fillRound(lamp, 3, rgb(0x0d0f12, 1));
            if (lit > 0.02f) fillRound(lamp, 3, rgb(color, MIN(lit, 1)));
            drawText([NSString stringWithUTF8String:names[i]], NSMidX(lamp), NSMidY(lamp), 0.5, 8, YES, rgb(lit > 0.5f ? 0x101214 : 0x7b838e, 1));
        }
        [self drawJack:outputOf(track) color:color lit:sends || (dragged == track && moved)];
        return;
    }
    if (track >= ROUTE_MIDI)
    {
        const Midi *m = &midis[track - ROUTE_MIDI];
        BOOL missing = isMissing(track);
        [self drawJack:inputOf(track) color:from >= 0 ? colorOf(from) : 0 lit:from >= 0];
        drawText(shorten(m->name, 9, 76), NSMinX(r) + 23, NSMinY(r) + 11, 0, 9, YES, rgb(missing ? 0x6b7480 : 0xf2f4f7, 1));
        NSString *channel = [NSString stringWithFormat:@"%d", m->channel];
        drawText(channel, NSMaxX(r) - 8, NSMinY(r) + 24, 1, 9, YES, rgb(missing ? 0x6b7480 : color, 1));
        if (from >= 0) drawText(nameOf(from), NSMinX(r) + 23, NSMinY(r) + 24, 0, 8, YES, rgb(missing || bypassed ? 0x6b7480 : colorOf(from), 1));
        return;
    }
    if (track >= ROUTE_WAVE)
    {
        BOOL played = from >= 0 && !bypassed;
        [self drawJack:inputOf(track) color:from >= 0 ? colorOf(from) : 0 lit:from >= 0];
        [self drawJack:outputOf(track) color:color lit:sends || (dragged == track && moved)];
        drawText(nameOf(track), NSMidX(r), NSMinY(r) + (played ? 9 : 15), 0.5, 10, YES, rgb(silent ? 0x6b7480 : 0xf2f4f7, 1));
        if (played) drawText(nameOf(from), NSMidX(r), NSMinY(r) + 20, 0.5, 7, YES, rgb(colorOf(from), 1));
        [self drawLevel:track in:NSMakeRect(NSMinX(r) + 7, NSMaxY(r) - 6, r.size.width - 14, 3)];
        if (isTuned(track)) fillCircle(NSMakePoint(NSMidX(r), NSMinY(r) + 2), 2, rgb(color, 1));
        return;
    }
    drawText(nameOf(track), NSMinX(r) + 9, NSMinY(r) + 11, 0, 12, YES, rgb(silent ? 0x6b7480 : 0xf2f4f7, 1));
    if (isTuned(track)) fillCircle(NSMakePoint(NSMaxX(r) - 12, NSMinY(r) + 11), 3, rgb(color, 1)); // son retouché
    // Son activité, à la source : on voit d'un coup d'œil quelles pistes le morceau utilise
    [self drawLevel:track in:NSMakeRect(NSMinX(r) + 9, NSMinY(r) + 21, r.size.width - 18, 4)];
    
    [self drawJack:inputOf(track) color:from >= 0 ? colorOf(from) : 0 lit:from >= 0];
    [self drawJack:outputOf(track) color:color lit:sends || (dragged == track && moved)];
    
    // Entre les deux prises : qui joue ici, ou une petite flèche. On entre à gauche, on sort à droite
    CGFloat x = NSMidX(r), y = NSMaxY(r) - 14;
    if (from >= 0 && !bypassed)
    {
        drawText(nameOf(from), x, y, 0.5, 9, YES, rgb(colorOf(from), 1));
        return;
    }
    NSBezierPath *arrow = [NSBezierPath bezierPath];
    [arrow moveToPoint:NSMakePoint(x - 3, y - 4)];
    [arrow lineToPoint:NSMakePoint(x + 2, y)];
    [arrow lineToPoint:NSMakePoint(x - 3, y + 4)];
    [arrow setLineWidth:1.5];
    [rgb(0x5a626e, 1) set];
    [arrow stroke];
}

// Un câble pend entre ses deux prises, d'autant plus qu'il est long. t : de 0 au départ à 1 à l'arrivée
static void hang(NSPoint a, NSPoint b, NSPoint *c1, NSPoint *c2)
{
    CGFloat sag = 26 + MIN(90, hypot(b.x - a.x, b.y - a.y) * 0.16);
    *c1 = NSMakePoint(a.x + (b.x - a.x) * 0.18, a.y + (b.y - a.y) * 0.1 + sag);
    *c2 = NSMakePoint(b.x - (b.x - a.x) * 0.18, b.y - (b.y - a.y) * 0.1 + sag);
    // Rien ne sort par le bas de la fenêtre
    c1->y = MIN(c1->y, viewHeight() - 10);
    c2->y = MIN(c2->y, viewHeight() - 10);
}

static NSPoint pointOn(NSPoint a, NSPoint c1, NSPoint c2, NSPoint b, CGFloat t)
{
    CGFloat u = 1 - t, k0 = u * u * u, k1 = 3 * u * u * t, k2 = 3 * u * t * t, k3 = t * t * t;
    return NSMakePoint(k0 * a.x + k1 * c1.x + k2 * c2.x + k3 * b.x, k0 * a.y + k1 * c1.y + k2 * c2.y + k3 * b.y);
}

- (void)drawCable:(int)track to:(NSPoint)b dim:(BOOL)dim loose:(BOOL)loose
{
    NSPoint a = outputOf(track), c1, c2;
    BOOL off = bypassed || (!loose && isMissing(setup.to[track]));
    int color = off ? 0x7b838e : colorOf(track);
    CGFloat alpha = dim ? 0.18 : 1;
    hang(a, b, &c1, &c2);
    
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path moveToPoint:a];
    [path curveToPoint:b controlPoint1:c1 controlPoint2:c2];
    [path setLineCapStyle:NSLineCapStyleRound];
    
    if (!dim)
    {
        NSAffineTransform *below = [NSAffineTransform transform];
        [below translateXBy:0 yBy:4];
        NSBezierPath *shadow = [below transformBezierPath:path];
        [shadow setLineCapStyle:NSLineCapStyleRound];
        [shadow setLineWidth:7];
        [rgb(0x000000, 0.28) set];
        [shadow stroke];
    }
    [path setLineWidth:6.5];
    [rgb(0x0d0f12, alpha) set];
    [path stroke];
    [path setLineWidth:4.5];
    [rgb(color, dim ? 0.25 : 0.92) set];
    [path stroke];
    if (!dim)
    {
        NSAffineTransform *above = [NSAffineTransform transform];
        [above translateXBy:0 yBy:-1];
        NSBezierPath *shine = [above transformBezierPath:path];
        [shine setLineWidth:1.2];
        [rgb(0xffffff, 0.35) set];
        [shine stroke];
        
        // Les notes qui passent
        if (!loose && !off && shown[track] > 0.02f)
        {
            int dots = MAX(2, (int)(hypot(b.x - a.x, b.y - a.y) / 90));
            for (int i = 0; i < dots; i++)
            {
                NSPoint p = pointOn(a, c1, c2, b, (i + phase) / dots);
                fillCircle(p, 6, rgb(color, 0.35 * MIN(shown[track], 1)));
                fillCircle(p, 2.6, rgb(0xffffff, 0.4 + 0.6 * MIN(shown[track], 1)));
            }
        }
    }
    
    // Les fiches
    for (int end = 0; end < 2; end++)
    {
        NSPoint p = end ? b : a;
        fillCircle(p, 6.5, rgb(0x0d0f12, alpha));
        fillCircle(p, 5.5, rgb(color, alpha));
        fillCircle(p, 2.2, rgb(0xffffff, dim ? 0.2 : 0.85));
    }
}

- (NSString *)status
{
    if (dragged >= 0 && moved)
    {
        if (hovered >= 0 && hovered != dragged && canReceive(hovered)) return [NSString stringWithFormat:L(@"%1$@ plays with the sound of %2$@."), longNameOf(dragged), longNameOf(hovered)];
        if (hovered < 0 && unplugged) return L(@"Release here to unplug the cable.");
        return L(@"Drop the cable on the track whose sound you want.");
    }
    if (hinted >= 0)
    {
        NSString *hint = [self hint];
        if (hint) return hint;
    }
    if (bypassed) return L(@"Bypassed: the song plays as it was written.");
    if (hovered >= 0)
    {
        int from = sourceOf(hovered), to = targetOf(hovered);
        NSString *name = longNameOf(hovered);
        if (from >= 0 && to >= 0) return [NSString stringWithFormat:L(@"%1$@ plays the notes of %2$@. Its own notes go to %3$@."), name, longNameOf(from), longNameOf(to)];
        if (from >= 0) return [NSString stringWithFormat:L(@"%1$@ plays the notes of %2$@. Its own notes are silent."), name, longNameOf(from)];
        if (to >= 0) return [NSString stringWithFormat:L(@"%1$@ plays with the sound of %2$@."), name, longNameOf(to)];
    }
    if ([self cableCount] > 0) return L(@"Click a track to adjust its sound. Double-click to unplug it.");
    return L(@"Drag a cable from one track to another: its notes will play with the sound of the other.");
}

- (void)drawRect:(NSRect)dirty
{
    [rgb(0x15181c, 1) set];
    NSRectFill([self bounds]);
    
    [L(@"Patchbay") drawAtPoint:NSMakePoint(16, 18) withAttributes:textStyle(14, YES, rgb(0xf2f4f7, 1))];
    int count = [self cableCount];
    BOOL usable = count > 0 || canUndo;
    drawButton(canUndo ? L(@"UNDO") : L(@"CLEAR"), [self clearRect], usable ? 0x31363e : 0x282c33, usable ? 0xa9b0ba : 0x5a626e);
    drawButton(L(@"OPEN"), [self openRect], 0x31363e, 0xa9b0ba);
    drawButton(L(@"SAVE"), [self saveRect], 0x31363e, 0xa9b0ba);
    drawButton(L(@"BYPASS"), [self bypassRect], bypassed ? 0xffc83d : 0x31363e, bypassed ? 0x101214 : 0xa9b0ba);
    
    for (int i = 0; i < BankCount; i++)
    {
        const Bank *bank = &kBanks[i];
        fillRound(NSMakeRect(bank->x, bank->y, bank->w, i == BankMidi ? midiHeight() : bank->h), 8, rgb(0x23272d, 1));
        fillRound(NSMakeRect(bank->x + 9, bank->y + 9, 4, 12), 2, rgb(bank->color, 1));
        drawText([NSString stringWithUTF8String:bank->title], bank->x + 20, bank->y + 15, 0, 12, YES, rgb(0xf2f4f7, 1));
    }
    for (int i = 0; i < ROUTE_TRACKS; i++) if (exists(i)) [self drawTile:i];
    NSRect plus = plusRect();
    fillRound(NSInsetRect(plus, -1.5, -1.5), 7.5, rgb(0x0d0f12, 1));
    fillRound(plus, 6, rgb(0x23272d, 1));
    drawText(@"+", NSMidX(plus), NSMidY(plus) - 1, 0.5, 18, YES, rgb(kBanks[BankMidi].color, 1));
    if (midiCount() == 0) drawText(L(@"Add a MIDI instrument"), NSMaxX(plus) + 14, NSMidY(plus), 0, 11, NO, rgb(0x8d95a0, 1));
    [self drawSide];
    
    // Sous la souris, une piste branchée : ses câbles passent devant, les autres s'effacent
    BOOL pulling = dragged >= 0 && moved;
    BOOL focus = pulling || (hovered >= 0 && (targetOf(hovered) >= 0 || sourceOf(hovered) >= 0));
    for (int front = 0; front < 2; front++)
        for (int i = 0; i < ROUTE_TRACKS; i++)
        {
            if (setup.to[i] < 0 || (pulling && dragged == i)) continue;
            BOOL dim = focus && (pulling || (i != hovered && setup.to[i] != hovered));
            if (dim == (front == 1)) continue;
            [self drawCable:i to:inputOf(setup.to[i]) dim:dim loose:NO];
        }
    if (pulling)
    {
        BOOL snap = hovered >= 0 && hovered != dragged && canReceive(hovered); // le câble se tend vers la prise
        [self drawCable:dragged to:snap ? inputOf(hovered) : hand dim:NO loose:YES];
    }
    
    // Par-dessus les câbles qui pendent
    fillRound(NSMakeRect(14, viewHeight() - 31, kViewW - 28, 22), 6, rgb(0x15181c, 0.82));
    drawText([self status], kViewW / 2, viewHeight() - 20, 0.5, 12, NO, rgb(bypassed ? 0xffc83d : 0xa9b0ba, 1));
}

@end

// ---------------------------------------------------------------------------
@implementation patchBay

+ (void)installWithEngine:(kssObject *)engine
{
    if (sharedBay) return;
    bayEngine = engine;
    
    loadSetup();
    applySetup();
    
    sharedBay = [[patchBay alloc] init];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:sharedBay selector:@selector(devicesChanged:) name:kssMidiChanged object:nil];
    [center addObserver:sharedBay selector:@selector(quitting:) name:NSApplicationWillTerminateNotification object:nil];
    [sharedBay performSelector:@selector(addMenuItem) withObject:nil afterDelay:0]; // le menu principal n'est pas toujours prêt avant
}

+ (void)readRoutes:(ROUTES *)routes
{
    *routes = setup;
    // Un appareil MIDI ne s'entend pas dans un WAV : ses pistes y gardent leur propre son
    for (int i = 0; i < ROUTE_TRACKS; i++) if (bypassed || !bayEngine || routes->to[i] >= ROUTE_MIDI) routes->to[i] = -1;
}

+ (void)reopen:(NSArray *)names
{
    if ([names containsObject:@"patchBay"]) [sharedBay showWindow:nil];
}

+ (BOOL)takesNoise
{
    return !bypassed && bayEngine && setup.to[ROUTE_NOISE] >= 0 && !isMissing(setup.to[ROUTE_NOISE]);
}

+ (int)sourceOfTrack:(int)track
{
    if (bypassed || !bayEngine) return track;
    int from = sourceOf(track);
    int to = targetOf(track);
    return from >= 0 ? from : to >= 0 && !isMissing(to) ? -1 : track;
}

// Un son FM du morceau n'a pas de nom : on dit de quel instrument de l'OPLL il est le plus proche
static NSString *fmNameOf(int track)
{
    int nearest = 0, number = [bayEngine patchInstrument:track sound:NULL nearest:&nearest];
    if (number < 0) return nil;
    if (number > 0 || track < ROUTE_OPL) return L(kFmNames[number & 15]);
    return [@"~" stringByAppendingString:L(kFmNames[nearest & 15])];
}

+ (NSString *)instrumentOfTrack:(int)track
{
    if (!bayEngine || track < ROUTE_OPLL || track >= ROUTE_MIDI) return @"";
    const BOOL patched = !bypassed && sourceOf(track) >= 0;
    const int mode = patched ? modeOf(track) : SoundSong;
    if (isFm(track))
    {
        if (mode == SoundCustom) return L(kFmNames[instruments[track] & 15]);
        NSString *name = fmNameOf(mode == SoundFollow ? sourceOf(track) : track);
        if (name || !patched) return name ? name : @"";
        // Le morceau ne donne aucun son à cette piste : kssroute.c en a un tout prêt pour chaque voie
        int voice = track - (track >= ROUTE_MOON ? ROUTE_MOON : track >= ROUTE_OPL ? ROUTE_OPL : ROUTE_OPLL);
        return L(kFmNames[voice % 15 + 1]);
    }
    if (!patched) return @"";
    if (isKit(track)) return L(@"Drums");
    int program = programOf(track);
    if (program) return [NSString stringWithUTF8String:kShortPrograms[program - 1]];
    NSString *path = mode == SoundCustom && setup.sound[track].sample ? samplePaths[track - ROUTE_WAVE] : nil;
    return path ? [[path lastPathComponent] stringByDeletingPathExtension] : @"";
}

+ (NSString *)instrumentOfTone:(int)tone
{
    int program = ROUTE_program_of_tone(tone);
    if (program > 0) return [NSString stringWithUTF8String:kShortPrograms[program - 1]];
    return program < 0 ? L(@"Drums") : [NSString stringWithFormat:@"ROM %d", tone];
}

- (id)init
{
    NSWindow *window = [[[NSWindow alloc] initWithContentRect:NSMakeRect(200, 160, kViewW, viewHeight())
                                                    styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
                                                      backing:NSBackingStoreBuffered
                                                        defer:YES] autorelease];
    self = [super initWithWindow:window];
    if (self)
    {
        [self setShouldCascadeWindows:NO];
        view = [[[patchBayView alloc] initWithFrame:NSMakeRect(0, 0, kViewW, viewHeight())] autorelease];
        [window setTitle:L(@"Patchbay")];
        [window setReleasedWhenClosed:NO];
        [window setContentView:view];
        [window setInitialFirstResponder:view];
        [window setBackgroundColor:rgb(0x15181c, 1)];
        [window setDelegate:self];
#ifdef __APPLE__
        [window setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]];
        [window setTitlebarAppearsTransparent:YES];
#endif
        [window center];
        [window setFrameAutosaveName:@"patchBay"];
        [view fitWindow]; // la place est retrouvée, mais la hauteur dépend des appareils MIDI
    }
    return self;
}

- (void)addMenuItem
{
    NSMenu *menu = [NSApp windowsMenu];
    if (menu == nil) menu = [[[NSApp mainMenu] itemAtIndex:0] submenu];
    NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:L(@"Patchbay") action:@selector(toggle:) keyEquivalent:@"3"] autorelease];
    [item setTarget:self];
    
    NSInteger desk = [menu indexOfItemWithTitle:L(@"Mixing Desk")];
    if (desk >= 0) [menu insertItem:item atIndex:desk + 1];
    else [menu addItem:item];
}

// Un appareil branché ou débranché pendant l'écoute
- (void)devicesChanged:(NSNotification *)notification
{
    applySetup();
    [view setNeedsDisplay:YES];
}

// Sans cela, la dernière note resterait tenue sur le synthétiseur
- (void)quitting:(NSNotification *)notification { [kssMidi silence]; }

- (void)toggle:(id)sender
{
    if ([[self window] isVisible]) [[self window] close];
    else [self showWindow:sender];
}

#pragma mark La vue ne vit que si la fenêtre est ouverte

- (void)showWindow:(id)sender
{
    [super showWindow:sender];
    if (refreshTimer) return;
    refreshTimer = [NSTimer timerWithTimeInterval:1.0 / 30 target:self selector:@selector(refresh:) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:refreshTimer forMode:NSRunLoopCommonModes];
}

- (void)refresh:(NSTimer *)timer
{
#ifdef __APPLE__
    if (!([[self window] occlusionState] & NSWindowOcclusionStateVisible)) return;
#endif
    [view refresh];
}

- (void)windowWillClose:(NSNotification *)notification
{
    [refreshTimer invalidate];
    refreshTimer = nil;
}

@end
