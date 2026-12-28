#import "exportwave.h"
#import "m3uParser.h"
#import "libKss.h"
#import "KSSArchive.h"

// ---------------------------------------------------------------------------
// Une erreur audio arrête l'export, pas l'application
// ---------------------------------------------------------------------------
static BOOL succeeded(OSStatus error, const char *operation)
{
    if (error == noErr) return YES;
    NSLog(@"Export : %s (%d)", operation, (int)error);
    return NO;
}

// ---------------------------------------------------------------------------
// Couleurs et outils, les mêmes que dans la table de mixage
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

static NSDictionary *textStyle(CGFloat size, BOOL bold, int color)
{
    NSMutableParagraphStyle *paragraph = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [paragraph setLineBreakMode:NSLineBreakByTruncatingMiddle]; // d'un chemin trop long, on garde le début et la fin
    return [NSDictionary dictionaryWithObjectsAndKeys:
            bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size], NSFontAttributeName,
            rgb(color, 1), NSForegroundColorAttributeName,
            paragraph, NSParagraphStyleAttributeName, nil];
}

// Durée d'un morceau avec son fondu, en secondes. 0 : rien à exporter.
static int lengthOfTrack(NSDictionary *track)
{
    int duration = [[track objectForKey:@"trackDuration"] intValue];
    return duration > 0 ? duration + [m3uParser fadeOfTrack:track duration:duration] : 0;
}

static NSString *timeText(int seconds)
{
    if (seconds >= 3600) return [NSString stringWithFormat:@"%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60];
    return [NSString stringWithFormat:@"%d:%02d", seconds / 60, seconds % 60];
}

// ---------------------------------------------------------------------------
// Le contenu de la fenêtre (vue retournée : y descend)
// ---------------------------------------------------------------------------
typedef enum { ButtonNone = -1, ButtonPlaylist = 0, ButtonFolder, ButtonShow, ButtonExport, ButtonCount } ExportButton;

static const CGFloat kViewW = 560, kViewH = 236, kMargin = 14, kBottomY = 138;

@interface exportView : NSView
{
    exportwave *owner;      // non retenu : il contient la vue
    NSString *playlist, *details, *folder, *status;
    double fraction;        // de 0 à 1
    BOOL ready, exporting, finished;
    ExportButton pressed;   // bouton tenu
    BOOL inside;            // la souris est toujours dessus
}
- (id)initWithOwner:(exportwave *)anOwner;
- (void)showPlaylist:(NSString *)name details:(NSString *)text;
- (void)showFolder:(NSString *)path;
- (void)showStatus:(NSString *)text fraction:(double)value;
- (void)setReady:(BOOL)isReady exporting:(BOOL)isExporting finished:(BOOL)isFinished;
@end

@implementation exportView

- (id)initWithOwner:(exportwave *)anOwner
{
    self = [super initWithFrame:NSMakeRect(0, 0, kViewW, kViewH)];
    if (self)
    {
        owner = anOwner;
        pressed = ButtonNone;
        status = @"Choose a playlist and a destination";
    }
    return self;
}

- (void)dealloc
{
    [playlist release];
    [details release];
    [folder release];
    [status release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

- (void)replace:(NSString **)old by:(NSString *)text
{
    NSString *copy = [text copy];
    [*old release];
    *old = copy;
    [self setNeedsDisplay:YES];
}

- (void)showPlaylist:(NSString *)name details:(NSString *)text
{
    [self replace:&playlist by:name];
    [self replace:&details by:text];
}

- (void)showFolder:(NSString *)path { [self replace:&folder by:path]; }

- (void)showStatus:(NSString *)text fraction:(double)value
{
    fraction = value < 0 ? 0 : value > 1 ? 1 : value;
    [self replace:&status by:text];
}

- (void)setReady:(BOOL)isReady exporting:(BOOL)isExporting finished:(BOOL)isFinished
{
    ready = isReady;
    exporting = isExporting;
    finished = isFinished;
    [self setNeedsDisplay:YES];
}

#pragma mark Boutons

- (NSRect)rectOfButton:(ExportButton)button
{
    CGFloat right = kViewW - kMargin - 13;
    switch (button)
    {
        case ButtonPlaylist: return NSMakeRect(right - 76, 32, 76, 24);
        case ButtonFolder:   return NSMakeRect(right - 76, 84, 76, 24);
        case ButtonShow:     return NSMakeRect(right - 76 - 8 - 116, kBottomY + 14, 116, 24);
        default:             return NSMakeRect(right - 76, kBottomY + 14, 76, 24);
    }
}

- (BOOL)isButtonActive:(ExportButton)button
{
    switch (button)
    {
        case ButtonPlaylist:
        case ButtonFolder: return !exporting;
        case ButtonShow:   return finished && !exporting;
        default:           return ready || exporting;
    }
}

- (ExportButton)buttonAt:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    for (int b = 0; b < ButtonCount; b++)
        if (NSPointInRect(p, [self rectOfButton:(ExportButton)b]) && [self isButtonActive:(ExportButton)b]) return (ExportButton)b;
    return ButtonNone;
}

- (void)mouseDown:(NSEvent *)event
{
    pressed = [self buttonAt:event];
    inside = YES;
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)event
{
    if (pressed == ButtonNone) return;
    BOOL now = [self buttonAt:event] == pressed;
    if (now == inside) return;
    inside = now;
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event
{
    ExportButton button = pressed;
    pressed = ButtonNone;
    [self setNeedsDisplay:YES];
    if (button == ButtonNone || [self buttonAt:event] != button) return;
    
    // Au tour suivant : le clic doit être fini avant d'ouvrir un panneau
    SEL actions[ButtonCount] = { @selector(choosePlaylist), @selector(chooseFolder), @selector(showInFinder), @selector(exportOrStop) };
    [owner performSelector:actions[button] withObject:nil afterDelay:0];
}

#pragma mark Dessin

- (void)drawButton:(ExportButton)button title:(NSString *)title color:(int)color
{
    NSRect r = [self rectOfButton:button];
    BOOL active = [self isButtonActive:button], down = pressed == button && inside, colored = color && active;
    fillRound(r, 5, rgb(0x0d0f12, 1));
    fillRound(NSInsetRect(r, 1, 1), 4, rgb(colored ? color : 0x31363e, down ? 0.6 : active ? 1 : 0.5));
    NSDictionary *style = textStyle(10, YES, colored ? 0x101214 : active ? 0xc3c9d2 : 0x6b7480);
    NSSize size = [title sizeWithAttributes:style];
    [title drawAtPoint:NSMakePoint(round(NSMidX(r) - size.width / 2), round(NSMidY(r) - size.height / 2)) withAttributes:style];
}

- (void)drawRight:(NSString *)text x:(CGFloat)x y:(CGFloat)y style:(NSDictionary *)style
{
    [text drawAtPoint:NSMakePoint(x - [text sizeWithAttributes:style].width, y) withAttributes:style];
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    CGFloat panelW = kViewW - kMargin * 2, left = kMargin + 13, right = kViewW - kMargin - 13, textW = right - left - 76 - 14;
    [rgb(0x15181c, 1) set];
    NSRectFill(b);
    fillRound(NSMakeRect(kMargin, kMargin, panelW, 112), 8, rgb(0x23272d, 1));
    fillRound(NSMakeRect(kMargin, kBottomY, panelW, kViewH - kBottomY - kMargin), 8, rgb(0x23272d, 1));
    
    // Source et destination
    NSDictionary *label = textStyle(10, YES, 0x8d95a0);
    [@"PLAYLIST" drawAtPoint:NSMakePoint(left, 25) withAttributes:label];
    if (details) [self drawRight:details x:left + textW y:25 style:textStyle(10, NO, 0x8d95a0)];
    [(playlist ? playlist : @"None") drawInRect:NSMakeRect(left, 40, textW, 18) withAttributes:textStyle(13, NO, playlist ? 0xf2f4f7 : 0x6b7480)];
    [@"DESTINATION" drawAtPoint:NSMakePoint(left, 77) withAttributes:label];
    [(folder ? folder : @"None") drawInRect:NSMakeRect(left, 92, textW, 18) withAttributes:textStyle(13, NO, folder ? 0xf2f4f7 : 0x6b7480)];
    [rgb(0x15181c, 1) set];
    NSRectFill(NSMakeRect(left, 69, right - left, 1));
    [self drawButton:ButtonPlaylist title:@"CHOOSE" color:0];
    [self drawButton:ButtonFolder title:@"CHOOSE" color:0];
    
    // Progression
    BOOL show = [self isButtonActive:ButtonShow];
    CGFloat statusW = [self rectOfButton:show ? ButtonShow : ButtonExport].origin.x - 14 - left;
    if (exporting)
    {
        NSString *percent = [NSString stringWithFormat:@"%.0f %%", floor(fraction * 100)];
        [self drawRight:percent x:left + statusW y:kBottomY + 17 style:textStyle(13, YES, 0x3ddc84)];
        statusW -= 52;
    }
    [status drawInRect:NSMakeRect(left, kBottomY + 17, statusW, 18) withAttributes:textStyle(13, exporting, 0xf2f4f7)];
    [self drawButton:ButtonExport title:(exporting ? @"STOP" : @"EXPORT") color:(exporting ? 0xffc83d : 0x3ddc84)];
    if (show) [self drawButton:ButtonShow title:@"SHOW IN FINDER" color:0];
    
    NSRect bar = NSMakeRect(left, kBottomY + 56, right - left, 8);
    fillRound(bar, 4, rgb(0x0d0f12, 1));
    bar.size.width *= fraction;
    if (bar.size.width >= 8) fillRound(bar, 4, rgb(0x3ddc84, 1));
}

@end

// ---------------------------------------------------------------------------
@interface exportwave ()
- (void)updateView:(BOOL)finished;
- (void)exportThread:(NSDictionary *)job;
@end

// ---------------------------------------------------------------------------
@implementation exportwave
// ---------------------------------------------------------------------------

#pragma mark Fenêtre

- (instancetype)initWithWindowNibName:(NSString *)nibName
{
    NSWindow *window = [[[NSWindow alloc] initWithContentRect:NSMakeRect(200, 200, kViewW, kViewH)
                                                    styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
                                                      backing:NSBackingStoreBuffered
                                                        defer:YES] autorelease];
    self = [super initWithWindow:window];
    if (self)
    {
        frequency = 44100;
        [self setShouldCascadeWindows:NO];
        
        view = [[[exportView alloc] initWithOwner:self] autorelease];
        [window setTitle:@"Export"];
        [window setReleasedWhenClosed:NO];
        [window setContentView:view];
        [window setBackgroundColor:rgb(0x15181c, 1)];
#ifdef __APPLE__
        [window setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]];
        [window setTitlebarAppearsTransparent:YES];
#endif
        [window center];
        [window setFrameAutosaveName:@"exportWindow"];
    }
    return self;
}

- (void)dealloc // jamais pendant un export : le fil d'export retient son contrôleur
{
    [m3uArray release];
    [folder release];
    [super dealloc];
}

- (void)updateView:(BOOL)finished
{
    [view setReady:([m3uArray count] && folder) exporting:exporting finished:finished];
}

#pragma mark Choix

- (void)choosePlaylist
{
    if (exporting) return;
    NSOpenPanel *op = [NSOpenPanel openPanel];
    [op setAllowedFileTypes:[NSArray arrayWithObjects:@"m3u", @"k3u", @"zip", nil]];
    if ([op runModal] != NSModalResponseOK || [self openPlaylist:[[op URL] path]]) return;
    
    // Rien à exporter : le choix précédent est conservé
    NSAlert *alert = [[NSAlert alloc] init];
    [alert setMessageText:@"No playlist found"];
    [alert setInformativeText:@"This file has no .k3u or .m3u playlist with tracks to export."];
    [alert runModal];
    [alert release];
}

- (BOOL)openPlaylist:(NSString *)path
{
    // Un zip : sa .k3u, sinon sa .m3u
    NSString *file = [KSSArchive isArchive:path] ? [KSSArchive playlistInArchive:path] : path;
    NSArray *list = nil;
    if (file)
    {
        m3uParser *parser = [[m3uParser alloc] init];
        list = [parser parseM3uFile:file];
        [parser release];
    }
    if ([list count] == 0) return NO;
    
    [list retain];
    [m3uArray release];
    m3uArray = list;
    
    int total = 0, count = (int)[m3uArray count];
    for (NSDictionary *track in m3uArray) total += lengthOfTrack(track);
    [view showPlaylist:[path lastPathComponent]
               details:[NSString stringWithFormat:@"%d track%@  -  %@", count, count > 1 ? @"s" : @"", timeText(total)]];
    [view showStatus:(folder ? @"Ready" : @"Choose a destination") fraction:0];
    [self updateView:NO];
    return YES;
}

- (void)chooseFolder
{
    if (exporting) return;
    NSOpenPanel *op = [NSOpenPanel openPanel];
    [op setCanCreateDirectories:YES];
    [op setCanChooseDirectories:YES];
    [op setCanChooseFiles:NO];
    [op setTitle:@"Select Destination Folder"];
    [op setMessage:@"Create or select a Folder"];
    if ([op runModal] == NSModalResponseOK) [self useFolder:[[op URL] path]];
}

- (void)useFolder:(NSString *)path
{
    NSString *copy = [path copy];
    [folder release];
    folder = copy;
    [view showFolder:[folder stringByAbbreviatingWithTildeInPath]];
    [view showStatus:([m3uArray count] ? @"Ready" : @"Choose a playlist") fraction:0];
    [self updateView:NO];
}

- (void)showInFinder
{
    if (folder) [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:folder]];
}

- (void)exportOrStop
{
    if (exporting)
    {
        stopAsked = YES;
        return;
    }
    if ([m3uArray count] == 0 || folder == nil) return;
    
    exporting = YES;
    stopAsked = NO;
    [view showStatus:@"Starting..." fraction:0];
    [self updateView:NO];
    
    // Le fil d'export travaille sur ses propres copies
    NSDictionary *job = [NSDictionary dictionaryWithObjectsAndKeys:
                         [NSArray arrayWithArray:m3uArray], @"tracks", [NSString stringWithString:folder], @"folder", nil];
    [NSThread detachNewThreadSelector:@selector(exportThread:) toTarget:self withObject:job];
}

#pragma mark Graph audio

static OSStatus renderFromUnit(void *inRefCon,
                               AudioUnitRenderActionFlags *ioActionFlags,
                               const AudioTimeStamp *inTimeStamp,
                               UInt32 inBusNumber,
                               UInt32 inNumberFrames,
                               AudioBufferList *ioData)
{
    exportwave *self = (__bridge exportwave *)inRefCon;
    return AudioUnitRender(self->m_MixerUnit, ioActionFlags, inTimeStamp,
                           inBusNumber, inNumberFrames, ioData);
}

static OSStatus renderFromEQ(void *inRefCon,
                             AudioUnitRenderActionFlags *ioActionFlags,
                             const AudioTimeStamp *inTimeStamp,
                             UInt32 inBusNumber,
                             UInt32 inNumberFrames,
                             AudioBufferList *ioData)
{
    exportwave *self = (__bridge exportwave *)inRefCon;
    return AudioUnitRender(self->m_EQUnit, ioActionFlags, inTimeStamp,
                           inBusNumber, inNumberFrames, ioData);
}

static OSStatus exportRenderCallback(void *inRefCon,
                                     AudioUnitRenderActionFlags *ioActionFlags,
                                     const AudioTimeStamp *inTimeStamp,
                                     UInt32 inBusNumber,
                                     UInt32 inNumberFrames,
                                     AudioBufferList *ioData)
{
    exportwave *self = (__bridge exportwave *)inRefCon;
    Float32 *out = (Float32 *)ioData->mBuffers[0].mData;

    for (UInt32 f = 0; f < inNumberFrames; f++) {
        out[f] = self->m_ChunkBuffer[self->m_CurrentChunkOffset + f][inBusNumber];
    }

    return noErr;
}

- (BOOL)buildGraph
{
    BOOL ok = YES;

    AudioComponentDescription mixerDesc  = {kAudioUnitType_Mixer,  kAudioUnitSubType_MultiChannelMixer, kAudioUnitManufacturer_Apple, 0, 0};
    AudioComponentDescription eqDesc     = {kAudioUnitType_Effect, kAudioUnitSubType_GraphicEQ,         kAudioUnitManufacturer_Apple, 0, 0};
    AudioComponentDescription reverbDesc = {kAudioUnitType_Effect, kAudioUnitSubType_Reverb2,           kAudioUnitManufacturer_Apple, 0, 0};

    AudioComponent mixerComp  = AudioComponentFindNext(NULL, &mixerDesc);
    AudioComponent eqComp     = AudioComponentFindNext(NULL, &eqDesc);
    AudioComponent reverbComp = AudioComponentFindNext(NULL, &reverbDesc);

    ok &= succeeded(AudioComponentInstanceNew(mixerComp,  &m_MixerUnit),  "Create MixerUnit failed");
    ok &= succeeded(AudioComponentInstanceNew(eqComp,     &m_EQUnit),     "Create EQUnit failed");
    ok &= succeeded(AudioComponentInstanceNew(reverbComp, &m_ReverbUnit), "Create ReverbUnit failed");

    if (!ok) return NO;

    // Format interne : stéréo 32-bit float non-interleaved
    AudioStreamBasicDescription asbd;
    memset(&asbd, 0, sizeof(asbd));
    asbd.mSampleRate       = frequency;
    asbd.mFormatID         = kAudioFormatLinearPCM;
    asbd.mFormatFlags      = kAudioFormatFlagIsFloat |
                             kAudioFormatFlagIsNonInterleaved |
                             kAudioFormatFlagIsPacked;
    asbd.mChannelsPerFrame = 2;
    asbd.mBitsPerChannel   = 32;
    asbd.mBytesPerFrame    = sizeof(Float32);
    asbd.mFramesPerPacket  = 1;
    asbd.mBytesPerPacket   = sizeof(Float32);

    // Format mono pour les entrées du mixer
    AudioStreamBasicDescription monoFormat = asbd;
    monoFormat.mChannelsPerFrame = 1;
    monoFormat.mBytesPerFrame    = sizeof(Float32);
    monoFormat.mBytesPerPacket   = sizeof(Float32);

    // Configurer le mixer : TOTAL_CHANNELS buses mono
    UInt32 busCount = TOTAL_CHANNELS;
    ok &= succeeded(AudioUnitSetProperty(m_MixerUnit,
                                    kAudioUnitProperty_ElementCount,
                                    kAudioUnitScope_Input, 0,
                                    &busCount, sizeof(busCount)),
               "Set Mixer Bus Count failed");

    for (UInt32 bus = 0; bus < busCount; bus++)
    {
        AURenderCallbackStruct inputProc;
        inputProc.inputProc       = exportRenderCallback;
        inputProc.inputProcRefCon = (__bridge void *)(self);
        ok &= succeeded(AudioUnitSetProperty(m_MixerUnit,
                                        kAudioUnitProperty_SetRenderCallback,
                                        kAudioUnitScope_Input, bus,
                                        &inputProc, sizeof(inputProc)),
                   "Set InputCallback failed");

        ok &= succeeded(AudioUnitSetProperty(m_MixerUnit,
                                        kAudioUnitProperty_StreamFormat,
                                        kAudioUnitScope_Input, bus,
                                        &monoFormat, sizeof(monoFormat)),
                   "Mixer Input Format failed");
    }

    // Volume de sortie du mixer
    AudioUnitSetParameter(m_MixerUnit, kMultiChannelMixerParam_Volume,
                          kAudioUnitScope_Output, 0, 0.5f, 0);

    // CORRECTION 3 : Définition des formats de flux pour l'ensemble des inter-connexions manuelles
    // 1. Sortie Mixer vers Entrée EQ
    ok &= succeeded(AudioUnitSetProperty(m_MixerUnit, kAudioUnitProperty_StreamFormat,
                                    kAudioUnitScope_Output, 0, &asbd, sizeof(asbd)),
               "Set Mixer Output Format failed");
    ok &= succeeded(AudioUnitSetProperty(m_EQUnit, kAudioUnitProperty_StreamFormat,
                                    kAudioUnitScope_Input, 0, &asbd, sizeof(asbd)),
               "Set EQ Input Format failed");

    // 2. Sortie EQ vers Entrée Reverb
    ok &= succeeded(AudioUnitSetProperty(m_EQUnit, kAudioUnitProperty_StreamFormat,
                                    kAudioUnitScope_Output, 0, &asbd, sizeof(asbd)),
               "Set EQ Output Format failed");
    ok &= succeeded(AudioUnitSetProperty(m_ReverbUnit, kAudioUnitProperty_StreamFormat,
                                    kAudioUnitScope_Input, 0, &asbd, sizeof(asbd)),
               "Set Reverb Input Format failed");

    // 3. Sortie Reverb (le point de rendu final)
    ok &= succeeded(AudioUnitSetProperty(m_ReverbUnit, kAudioUnitProperty_StreamFormat,
                                    kAudioUnitScope_Output, 0, &asbd, sizeof(asbd)),
               "Set Reverb Output Format failed");

    UInt32 maxFrames = EXPORT_CHUNK_SIZE;
    succeeded(AudioUnitSetProperty(m_MixerUnit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, sizeof(maxFrames)), "Set MaxFrames Mixer failed"); // sans gravité

    succeeded(AudioUnitSetProperty(m_EQUnit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, sizeof(maxFrames)), "Set MaxFrames EQ failed"); // sans gravité

    succeeded(AudioUnitSetProperty(m_ReverbUnit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, sizeof(maxFrames)), "Set MaxFrames Reverb failed"); // sans gravité
  
    // Câblage manuel : sortie mixer → entrée EQ → entrée reverb
    AURenderCallbackStruct mixerToEQ;
    mixerToEQ.inputProc       = renderFromUnit;
    mixerToEQ.inputProcRefCon = (__bridge void *)(self);
    AudioUnitSetProperty(m_EQUnit, kAudioUnitProperty_SetRenderCallback,
                         kAudioUnitScope_Input, 0, &mixerToEQ, sizeof(mixerToEQ));

    AURenderCallbackStruct eqToReverb;
    eqToReverb.inputProc       = renderFromEQ;
    eqToReverb.inputProcRefCon = (__bridge void *)(self);
    AudioUnitSetProperty(m_ReverbUnit, kAudioUnitProperty_SetRenderCallback,
                         kAudioUnitScope_Input, 0, &eqToReverb, sizeof(eqToReverb));

    // Initialiser les trois unités
    ok &= succeeded(AudioUnitInitialize(m_MixerUnit),  "Initialize MixerUnit failed");
    ok &= succeeded(AudioUnitInitialize(m_EQUnit),     "Initialize EQUnit failed");
    ok &= succeeded(AudioUnitInitialize(m_ReverbUnit), "Initialize ReverbUnit failed");
    return ok;
}

- (void)closeGraph
{
    AudioUnit *units[3] = { &m_ReverbUnit, &m_EQUnit, &m_MixerUnit };
    for (int i = 0; i < 3; i++)
    {
        if (*units[i] == NULL) continue;
        AudioUnitUninitialize(*units[i]);
        AudioComponentInstanceDispose(*units[i]);
        *units[i] = NULL;
    }
}

// ---------------------------------------------------------------------------
// Réglages repris de la lecture : panoramiques, égaliseur et réverbération
// ---------------------------------------------------------------------------
- (void)loadSettings
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

    // --- Vol et Pan des 45 buses ---
    for (UInt32 bus = 0; bus < TOTAL_CHANNELS; bus++)
    {
        // Volontairement à fond : l'export ignore les volumes de la table de mixage
        AudioUnitSetParameter(m_MixerUnit, kMultiChannelMixerParam_Volume,
                              kAudioUnitScope_Input, bus, 1.0f, 0);

        NSString *panKey = [NSString stringWithFormat:@"pan-%u", (unsigned int)bus];
        float defaultPan = (bus < 41) ? 0.0f : (bus & 1) ? -1.0f : 1.0f; // MoonSound : 41/43 à gauche, 42/44 à droite
        float pan = [defaults objectForKey:panKey] ? [defaults floatForKey:panKey] : defaultPan;
        AudioUnitSetParameter(m_MixerUnit, kMultiChannelMixerParam_Pan,
                              kAudioUnitScope_Input, bus, pan, 0);
    }

    // --- EQ ---
    // --- AMÉLIORATION EQ : Application des 9 sliders sur les 31 bandes ---
        int ranges[9][2] = {
            {0, 3},   // Slider 0 (Très Graves) -> Bandes 0 à 3
            {4, 7},   // Slider 1               -> Bandes 4 à 7
            {8, 10},  // Slider 2               -> Bandes 8 à 10
            {11, 13}, // Slider 3 (Bas-médiums)  -> Bandes 11 à 13
            {14, 17}, // Slider 4 (Médiums)     -> Bandes 14 à 17
            {18, 20}, // Slider 5 (Hauts-médiums)-> Bandes 18 à 20
            {21, 24}, // Slider 6               -> Bandes 21 à 24
            {25, 28}, // Slider 7 (Aigus)       -> Bandes 25 à 28
            {29, 30}  // Slider 8 (Super Aigus) -> Bandes 29 à 30
        };

        for (int sliderIndex = 0; sliderIndex < 9; sliderIndex++)
        {
            NSString *eqKey = [NSString stringWithFormat:@"EQ_Slider_%d", sliderIndex];
            float rawSliderValue = [defaults objectForKey:eqKey] ? [defaults floatForKey:eqKey] : 0.0f;
            
            // 1. AJUSTEMENT DE L'ÉCHELLE (À adapter selon ton UI)
            // SI ton slider va de 0.0 à 1.0 (centre à 0.5), cette ligne convertit en vraye échelle +/- 12 dB :
            // float gainInDecibels = (rawSliderValue - 0.5f) * 24.0f;
            
            // SI ton slider va déjà de -12.0 à +12.0 dans ton interface, garde la valeur brute :
            float gainInDecibels = rawSliderValue;
            
            // Sécurité pour ne pas dépasser les limites de l'Audio Unit d'Apple
            if (gainInDecibels > 12.0f)  gainInDecibels = 12.0f;
            if (gainInDecibels < -12.0f) gainInDecibels = -12.0f;
            
            int startBand = ranges[sliderIndex][0];
            int endBand = ranges[sliderIndex][1];
            
            // 2. APPLICATION SUR LA PLAGE DE BANDES
            for (int band = startBand; band <= endBand; band++) {
                // Optionnel : Tu peux appliquer un léger lissage ici si tu constates
                // que les coupures entre les groupes de fréquences sont trop brutales.
                AudioUnitSetParameter(m_EQUnit, (AudioUnitParameterID)band,
                                      kAudioUnitScope_Global, 0, gainInDecibels, 0);
            }
 
        }

    // Contourné dans Effects : contourné ici aussi
    UInt32 bypass = [defaults boolForKey:@"EQ_Bypass"] ? 1 : 0;
    succeeded(AudioUnitSetProperty(m_EQUnit, kAudioUnitProperty_BypassEffect, kAudioUnitScope_Global, 0,
                                   &bypass, sizeof(bypass)), "Set EQ Bypass failed"); // sans gravité

    // --- Reverb ---
    float reverbWetness = [defaults objectForKey:@"reverbWetness"] ? [defaults floatForKey:@"reverbWetness"] : 0.0f;
    AudioUnitSetParameter(m_ReverbUnit, kReverb2Param_DryWetMix,
                          kAudioUnitScope_Global, 0, reverbWetness, 0);
}

#pragma mark Export

// Une tranche de son à travers le graph, puis dans le fichier. Renvoie NO si le disque ou l'audio refuse.
- (BOOL)writeFrames:(UInt32)numFrames toFile:(AudioFileID)audioFile position:(SInt64 *)position
              left:(Float32 *)left right:(Float32 *)right output:(int16_t *)output
{
    // AudioBufferList n'a de place que pour un tampon ; il en faut deux
    char room[sizeof(AudioBufferList) + sizeof(AudioBuffer)] __attribute__((aligned(16)));
    AudioBufferList *buffers = (AudioBufferList *)room;
    buffers->mNumberBuffers = 2;
    AudioBuffer *side = buffers->mBuffers;
    for (int i = 0; i < 2; i++)
    {
        side[i].mNumberChannels = 1;
        side[i].mDataByteSize = numFrames * sizeof(Float32);
        side[i].mData = i ? right : left;
    }
    
    AudioTimeStamp timeStamp;
    memset(&timeStamp, 0, sizeof(timeStamp));
    timeStamp.mFlags = kAudioTimeStampSampleTimeValid;
    timeStamp.mSampleTime = *position / (2 * sizeof(int16_t));
    
    // On tire les échantillons depuis la réverbération, au bout de la chaîne
    AudioUnitRenderActionFlags flags = 0;
    if (!succeeded(AudioUnitRender(m_ReverbUnit, &flags, &timeStamp, 0, numFrames, buffers), "AudioUnitRender failed")) return NO;
    
    const Float32 *in[2] = { (const Float32 *)side[0].mData, (const Float32 *)side[1].mData };
    for (UInt32 f = 0; f < numFrames; f++)
    {
        for (int i = 0; i < 2; i++)
        {
            float v = in[i][f] * 32767.0f;
            if (v >  32767.0f) v =  32767.0f;
            if (v < -32768.0f) v = -32768.0f;
            output[f * 2 + i] = (int16_t)v;
        }
    }
    
    UInt32 bytes = numFrames * 2 * sizeof(int16_t);
    if (!succeeded(AudioFileWriteBytes(audioFile, false, *position, &bytes, output), "AudioFileWriteBytes failed")) return NO;
    *position += bytes;
    return YES;
}

- (void)convertFrames:(UInt32)count from:(const KSSPLAY_PER_CH_OUT *)raw
{
    const float inv32768 = 1.0f / 32768.0f;
    for (UInt32 n = 0; n < count; n++)
    {
        float *out = m_ChunkBuffer[n];
        for (int k = 0; k < 3;  k++) out[k]      = ((float)raw[n].psg[k] + (float)raw[n].sng[k]) * inv32768;
        out[3] = (float)raw[n].sng[3] * inv32768;
        for (int k = 0; k < 5;  k++) out[4  + k] = (float)raw[n].scc[k]  * inv32768;
        for (int k = 0; k < 15; k++) out[9  + k] = (float)raw[n].opll[k] * inv32768;
        for (int k = 0; k < 15; k++) out[24 + k] = (float)raw[n].opl[k]  * inv32768;
        for (int k = 0; k < 2;  k++) out[39 + k] = (float)raw[n].dac[k]  * inv32768;
        for (int k = 0; k < 4;  k++) out[41 + k] = (float)raw[n].opl4[k] * inv32768; // FM G, FM D, ondes G, ondes D
    }
}

// Le fondu de fin, avant l'égaliseur et la réverbération, comme à l'écoute
- (void)fadeFrames:(UInt32)count at:(SInt64)first duration:(int)duration fade:(int)fade
{
    if (kssFadeGain(first + count, duration, fade) >= 1.0f) return;
    for (UInt32 n = 0; n < count; n++)
    {
        float gain = kssFadeGain(first + n, duration, fade);
        for (int i = 0; i < TOTAL_CHANNELS; i++) m_ChunkBuffer[n][i] *= gain;
    }
}

- (BOOL)openEngine
{
    kssplay = KSSPLAY_new(frequency, 2, 16);
    if (kssplay == NULL) return NO;
    KSSPLAY_set_device_quality(kssplay, EDSC_PSG,  YES);
    KSSPLAY_set_device_quality(kssplay, EDSC_SCC,  YES);
    KSSPLAY_set_device_quality(kssplay, EDSC_OPL,  YES);
    KSSPLAY_set_device_quality(kssplay, EDSC_OPLL, YES);
    
    // MoonSound : même ROM d'ondes (facultative) que pour la lecture dans libKss.m
    NSString *rom = [[NSBundle mainBundle] pathForResource:@"yrw801" ofType:@"rom"];
    if (rom == nil)
    {
        NSString *support = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject];
        rom = [support stringByAppendingPathComponent:@"KSS-X/yrw801.rom"];
    }
    KSSPLAY_load_opl4_rom(kssplay, [rom fileSystemRepresentation]);
    
    if (![self buildGraph]) return NO;
    [self loadSettings];
    return YES;
}

- (void)report:(NSString *)text fraction:(double)value
{
    dispatch_async(dispatch_get_main_queue(), ^{ [view showStatus:text fraction:value]; });
}

- (void)exportThread:(NSDictionary *)job
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSArray *tracks = [job objectForKey:@"tracks"];
    NSString *path = [job objectForKey:@"folder"], *problem = nil;
    int count = (int)[tracks count], written = 0;
    double total = 0, done = 0; // en secondes de musique
    for (NSDictionary *track in tracks) total += lengthOfTrack(track);
    
    KSSPLAY_PER_CH_OUT *raw = malloc(EXPORT_CHUNK_SIZE * sizeof(KSSPLAY_PER_CH_OUT));
    Float32 *left = malloc(EXPORT_CHUNK_SIZE * sizeof(Float32)), *right = malloc(EXPORT_CHUNK_SIZE * sizeof(Float32));
    int16_t *output = malloc(EXPORT_CHUNK_SIZE * 2 * sizeof(int16_t));
    if (!raw || !left || !right || !output || ![self openEngine]) problem = @"The audio engine could not start";
    
    // WAV 16 bits stéréo
    AudioStreamBasicDescription asbd;
    memset(&asbd, 0, sizeof(asbd));
    asbd.mSampleRate       = frequency;
    asbd.mFormatID         = kAudioFormatLinearPCM;
    asbd.mFormatFlags      = kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
    asbd.mChannelsPerFrame = 2;
    asbd.mBitsPerChannel   = 16;
    asbd.mBytesPerFrame    = 4;
    asbd.mFramesPerPacket  = 1;
    asbd.mBytesPerPacket   = 4;
    
    for (int i = 0; i < count && !stopAsked && !problem; i++)
    {
        NSAutoreleasePool *trackPool = [[NSAutoreleasePool alloc] init];
        NSDictionary *track = [tracks objectAtIndex:i];
        NSString *title = [track objectForKey:@"trackTitle"];
        if ([title length] == 0) title = @"Untitled";
        int duration = [[track objectForKey:@"trackDuration"] intValue], length = lengthOfTrack(track);
        
        // Le chemin peut désigner un fichier dans un zip : /Musique/Jeu.zip/Jeu.kss
        const char *file = [[track objectForKey:@"fileLocation"] UTF8String];
        KSS *kss = file && duration > 0 ? KSS_load_file((char *)file) : NULL;
        if (kss == NULL)
        {
            NSLog(@"Export : morceau ignoré (%s)", file ? file : "sans fichier");
            done += length;
            [trackPool release];
            continue;
        }
        
        NSString *name = [path stringByAppendingPathComponent:[[m3uParser nameOfTrack:track number:i + 1 of:count] stringByAppendingString:@".wav"]];
        AudioFileID audioFile = NULL;
        if (!succeeded(AudioFileCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:name], kAudioFileWAVEType, &asbd,
                                              kAudioFileFlags_EraseFile, &audioFile), "AudioFileCreateWithURL failed"))
            problem = @"Can't write in this folder";
        else
        {
            KSSPLAY_set_data(kssplay, kss);
            KSSPLAY_reset(kssplay, [[track objectForKey:@"trackNumber"] intValue], 0);
            
            // La réverbération du morceau précédent ne doit pas déborder sur celui-ci
            AudioUnitReset(m_MixerUnit,  kAudioUnitScope_Global, 0);
            AudioUnitReset(m_EQUnit,     kAudioUnitScope_Global, 0);
            AudioUnitReset(m_ReverbUnit, kAudioUnitScope_Global, 0);
            
            NSString *text = [NSString stringWithFormat:@"%d / %d   %@", i + 1, count, title];
            SInt64 position = 0, framesTotal = (SInt64)length * frequency, framesDone = 0;
            int shown = -1;
            while (framesDone < framesTotal && !stopAsked && !problem)
            {
                UInt32 frames = (UInt32)MIN(framesTotal - framesDone, EXPORT_CHUNK_SIZE);
                KSSPLAY_calc_per_ch(kssplay, raw, frames);
                [self convertFrames:frames from:raw];
                [self fadeFrames:frames at:framesDone duration:duration fade:length - duration];
                m_CurrentChunkOffset = 0;
                if (![self writeFrames:frames toFile:audioFile position:&position left:left right:right output:output])
                    problem = @"Export failed: check the free space on the disk";
                framesDone += frames;
                
                double fraction = (done + (double)framesDone / frequency) / total;
                if ((int)(fraction * 500) != shown) // inutile de redessiner plus finement
                {
                    shown = (int)(fraction * 500);
                    [self report:text fraction:fraction];
                }
            }
            AudioFileClose(audioFile);
            if (framesDone < framesTotal || problem) [[NSFileManager defaultManager] removeItemAtPath:name error:NULL]; // incomplet
            else written++;
        }
        KSS_delete(kss);
        done += length;
        [trackPool release];
    }
    
    if (kssplay) KSSPLAY_delete(kssplay);
    kssplay = NULL;
    [self closeGraph];
    free(raw);
    free(left);
    free(right);
    free(output);
    
    NSString *files = [NSString stringWithFormat:@"%d file%@", written, written > 1 ? @"s" : @""], *text;
    BOOL stopped = stopAsked && !problem && written < count, complete = !problem && !stopped;
    if (problem) text = problem;
    else if (stopped) text = [NSString stringWithFormat:@"Stopped: %@ exported", files];
    else if (written < count) text = [NSString stringWithFormat:@"Done: %@, %d skipped", files, count - written];
    else text = [NSString stringWithFormat:@"Done: %@", files];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        exporting = NO;
        [view showStatus:text fraction:(complete ? 1 : 0)];
        [self updateView:written > 0];
    });
    [pool release];
}

@end
