#import "vstRack.h"
#import "pluginWindow.h"
#import "darkAlert.h"
#import "localized.h"
#include <pthread.h>
#include <unistd.h>

NSString * const rackChanged = @"rackChanged";

// Les méthodes de mainMenu utilisées ici
@interface NSObject (rackCoordinator)
- (void)showEffects;
- (void)toggleEqualizerBypass;
@end

// ---------------------------------------------------------------------------
// Fil audio. Pendant qu'on change la chaîne, le son baisse, se tait un instant, puis remonte : pas de claquement.
// ---------------------------------------------------------------------------
static pthread_mutex_t gate = PTHREAD_MUTEX_INITIALIZER;
static CHAIN live;
static volatile int hush;           // le fil principal demande le silence
static float level = 1;             // fil audio seulement
static _Atomic int silent;          // il est obtenu
static volatile int heard;          // du son est déjà passé par ici
static const float kHush = 1.0f / 256;

void vstRackSound(AudioUnitRenderActionFlags *flags, UInt32 frames, AudioBufferList *data)
{
    if (data == NULL || data->mNumberBuffers == 0) return;
    // Un tampon par côté, ou les deux côtés entrelacés dans un seul
    AudioBuffer *buffers = data->mBuffers;
    int step = buffers[0].mNumberChannels ? (int)buffers[0].mNumberChannels : 1;
    float *left = (float *)buffers[0].mData, *right = data->mNumberBuffers > 1 ? (float *)buffers[1].mData : step > 1 ? left + 1 : NULL;
    if (left == NULL || right == NULL) return;
    heard = 1;
    
    if (pthread_mutex_trylock(&gate) == 0)
    {
        CHAIN_process(&live, left, right, step, (int)frames);
        // Un écho continue après la musique : ce n'est plus du silence
        if (live.count) *flags &= ~(AudioUnitRenderActionFlags)kAudioUnitRenderAction_OutputIsSilence;
        pthread_mutex_unlock(&gate);
    }
    else level = 0; // la chaîne change en ce moment même
    
    if (!hush && level == 1) return;
    for (UInt32 i = 0; i < frames; i++)
    {
        level += hush ? -kHush : kHush;
        level = level < 0 ? 0 : level > 1 ? 1 : level;
        left[i * step] *= level;
        right[i * step] *= level;
    }
    silent = level == 0;
}

// ---------------------------------------------------------------------------
@interface CAOutputUnit (VstRack)
- (CHAIN_UNIT *)rackUnit:(ChainKind)kind;
@end

@implementation CAOutputUnit (VstRack)
- (CHAIN_UNIT *)rackUnit:(ChainKind)kind { return kind == ChainEQ ? m_EQ : kind == ChainReverb ? m_Reverb : NULL; }
@end

@interface kssObject (VstRack)
- (CHAIN_UNIT *)rackUnit:(ChainKind)kind;
@end

@implementation kssObject (VstRack)
- (CHAIN_UNIT *)rackUnit:(ChainKind)kind { return [m_OutputUnit rackUnit:kind]; }
@end

static kssObject *rackEngine;
static vstRack   *shared;
static const double kRate = 44100; // celle du mixeur

// Ce qui change la chaîne passe par ici
static void change(void (^edit)(void))
{
    silent = 0;
    hush = 1;
    for (int i = 0; i < 40 && !silent && heard && [rackEngine isRunning]; i++) usleep(2000);
    pthread_mutex_lock(&gate);
    edit();
    pthread_mutex_unlock(&gate);
    hush = 0;
}

// ---------------------------------------------------------------------------
// Un emplacement
// ---------------------------------------------------------------------------
@interface rackSlot : NSObject
{
    @public
    ChainKind     kind;
    NSString     *uid, *name, *maker;
    BOOL          bypassed;     // sauf pour l'égaliseur : son BYPASS est celui de la fenêtre Effects
    AudioComponentDescription which; // ChainAU
    NSString     *path;         // ChainVST
    NSData       *classId;
    
    CHAIN_UNIT   *unit;         // possédé pour ChainAU
    VSTHOST      *vst;
    pluginWindow *window;
    NSString     *problem;      // pourquoi il n'est pas chargé
    BOOL          held;         // il a fait planter KSS-X : on attend qu'on le redemande
}
@end

static void change_text(NSString **place, NSString *text)
{
    NSString *copy = [text copy];
    [*place release];
    *place = copy;
}

static NSString *settingsFile(NSString *key)
{
    NSString *folder = [[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) objectAtIndex:0]
                        stringByAppendingPathComponent:@"KSS-X/Plugins"];
    [[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    return [folder stringByAppendingPathComponent:[key stringByAppendingPathExtension:@"kssxvst"]];
}

static NSData *stateOfVst(VSTHOST *host)
{
    int size = 0;
    void *state = VST_get_state(host, &size);
    return state ? [NSData dataWithBytesNoCopy:state length:(NSUInteger)size freeWhenDone:YES] : nil;
}

@implementation rackSlot

- (void)dealloc
{
    [uid release];
    [name release];
    [maker release];
    [path release];
    [classId release];
    [problem release];
    [super dealloc];
}

- (BOOL)isPlugin { return kind == ChainAU || kind == ChainVST; }
- (BOOL)isReady  { return unit != NULL || vst != NULL; }

- (BOOL)isBypassed
{
    return kind == ChainEQ ? [[NSUserDefaults standardUserDefaults] boolForKey:@"EQ_Bypass"] : bypassed;
}

- (NSString *)title
{
    return kind == ChainEQ ? L(@"Equalizer") : kind == ChainReverb ? L(@"Reverb|rack") : [name length] ? name : @"?";
}

- (NSString *)details
{
    if ([self isPlugin] && ![self isReady]) return L(@"Not loaded. Click to know more.");
    NSString *format = kind == ChainVST ? @"VST3" : @"Audio Unit", *author = [self isPlugin] ? maker : @"Apple";
    return [author length] ? [NSString stringWithFormat:@"%@  -  %@", format, author] : format;
}

// Sous quel nom se gardent les derniers réglages de ce plugin, pour la prochaine fois qu'on l'ajoute
- (NSString *)sortKey
{
    if (kind == ChainAU) return [NSString stringWithFormat:@"au-%08x-%08x-%08x", (unsigned)which.componentType, (unsigned)which.componentSubType,
                                 (unsigned)which.componentManufacturer];
    NSMutableString *key = [NSMutableString string];
    const uint8_t *bytes = [classId bytes];
    for (NSUInteger i = 0; i < [classId length]; i++) [key appendFormat:@"%02x", bytes[i]];
    return key;
}

- (NSData *)state { return kind == ChainAU ? CHAIN_unit_state(unit) : vst ? stateOfVst(vst) : nil; }

- (void)keepSettings
{
    if (![self isPlugin] || ![self isReady]) return;
    NSData *state = [self state];
    [state writeToFile:settingsFile(uid) atomically:YES];
    [state writeToFile:settingsFile([self sortKey]) atomically:YES];
}

- (NSDictionary *)record // pour les préférences
{
    static NSString * const names[ChainKindCount] = { @"eq", @"reverb", @"au", @"vst" };
    NSMutableDictionary *record = [NSMutableDictionary dictionaryWithObjectsAndKeys:names[kind], @"kind", uid, @"uid",
                                   [NSNumber numberWithBool:bypassed], @"bypassed",
                                   [NSNumber numberWithBool:held], @"held", nil];
    if (name)  [record setObject:name forKey:@"name"];
    if (maker) [record setObject:maker forKey:@"maker"];
    if (path)  [record setObject:path forKey:@"path"];
    if (classId) [record setObject:classId forKey:@"class"];
    if (kind == ChainAU) [record setObject:[NSArray arrayWithObjects:[NSNumber numberWithUnsignedInt:which.componentType],
        [NSNumber numberWithUnsignedInt:which.componentSubType], [NSNumber numberWithUnsignedInt:which.componentManufacturer], nil] forKey:@"unit"];
    return record;
}

static AudioComponentDescription descriptionOf(NSArray *numbers)
{
    AudioComponentDescription which = { 0, 0, 0, 0, 0 };
    if ([numbers count] != 3) return which;
    which.componentType         = [[numbers objectAtIndex:0] unsignedIntValue];
    which.componentSubType      = [[numbers objectAtIndex:1] unsignedIntValue];
    which.componentManufacturer = [[numbers objectAtIndex:2] unsignedIntValue];
    return which;
}

+ (rackSlot *)slotOfKind:(ChainKind)kind
{
    rackSlot *slot = [[[rackSlot alloc] init] autorelease];
    slot->kind = kind;
    slot->uid = [[[NSUUID UUID] UUIDString] copy];
    return slot;
}

+ (rackSlot *)slotFromRecord:(NSDictionary *)record // nil : écrit par une version plus récente, ou abîmé
{
    NSString *word = [record isKindOfClass:[NSDictionary class]] ? [record objectForKey:@"kind"] : nil;
    NSUInteger kind = word ? [[NSArray arrayWithObjects:@"eq", @"reverb", @"au", @"vst", nil] indexOfObject:word] : NSNotFound;
    if (kind == NSNotFound) return nil;
    rackSlot *slot = [rackSlot slotOfKind:(ChainKind)kind];
    if ([record objectForKey:@"uid"]) change_text(&slot->uid, [record objectForKey:@"uid"]);
    slot->bypassed = [[record objectForKey:@"bypassed"] boolValue];
    slot->held = [[record objectForKey:@"held"] boolValue];
    slot->name    = [[record objectForKey:@"name"] copy];
    slot->maker   = [[record objectForKey:@"maker"] copy];
    slot->path    = [[record objectForKey:@"path"] copy];
    slot->classId = [[record objectForKey:@"class"] copy];
    slot->which   = descriptionOf([record objectForKey:@"unit"]);
    if (slot->kind == ChainVST && (slot->path == nil || [slot->classId length] != 16)) return nil;
    if (slot->kind == ChainAU && slot->which.componentType == 0) return nil;
    return slot;
}

#pragma mark Charger

static NSString *textFor(VSTERROR error, const char *detail)
{
    if (error == VstNotVst3)  return L(@"This file is not a VST3 plugin.");
    if (error == VstNoEffect) return L(@"This plugin does not transform sound: it is probably an instrument. KSS-X needs an effect.");
    if (error == VstRefused)  return L(@"The plugin refused to start.");
    NSString *reason = detail[0] ? [NSString stringWithUTF8String:detail] : nil;
    NSString *text = L(@"macOS could not load it. It may be made for another kind of Mac, or blocked because it comes from the Internet and Apple does not know its author.");
    return reason ? [NSString stringWithFormat:@"%@\n\n%@", text, reason] : text;
}

- (void)load // problem dit ensuite ce qui a échoué
{
    if ([self isReady]) return;
    change_text(&problem, nil);
    if (kind == ChainAU)
    {
        unit = CHAIN_new_unit(ChainAU, &which, kRate, NO);
        AudioComponentDescription wanted = which;
        if (unit == NULL) change_text(&problem, AudioComponentFindNext(NULL, &wanted) ? L(@"The plugin refused to start.") : L(@"This plugin is no longer on this Mac."));
    }
    else if (![[NSFileManager defaultManager] fileExistsAtPath:path])
        change_text(&problem, [NSString stringWithFormat:L(@"The file is no longer there: %@"), [path stringByAbbreviatingWithTildeInPath]]);
    else
    {
        VSTERROR error = VstOk;
        char detail[512];
        VST_MODULE *module = VST_open([path fileSystemRepresentation], &error, detail, sizeof(detail));
        if (module) vst = VST_new(module, [classId bytes], kRate, 0, &error);
        if (vst == NULL) change_text(&problem, textFor(error, detail));
    }
    if (![self isReady]) return;
    
    NSData *state = [NSData dataWithContentsOfFile:settingsFile(uid)];
    if (state == nil) state = [NSData dataWithContentsOfFile:settingsFile([self sortKey])];
    if (state && unit) CHAIN_set_unit_state(unit, state);
    if (state && vst) VST_set_state(vst, [state bytes], (int)[state length]);
    if (vst) VST_set_on(vst, !bypassed, 1);
}

- (void)unload // quand la chaîne ne s'en sert plus
{
    [window shut];
    [window release];
    window = nil;
    if (kind == ChainAU) CHAIN_delete_unit(unit);
    unit = NULL;
    VST_delete(vst);
    vst = NULL;
}

- (void)showWindow
{
    if (window == nil)
        window = [[pluginWindow alloc] initWithVst:vst unit:(unit ? unit->unit : NULL) title:[self title] key:[@"plugin-" stringByAppendingString:uid]];
    [window showWindow:nil];
    [[window window] makeKeyAndOrderFront:nil];
}

@end

// ---------------------------------------------------------------------------
// Dessin, comme dans la fenêtre Effects (la vue est retournée : y descend)
// ---------------------------------------------------------------------------
static const CGFloat kWidth = 440, kTop = 40, kRow = 46, kGap = 6, kSide = 14;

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

static void drawText(NSString *text, NSRect rect, CGFloat size, BOOL bold, int color, NSTextAlignment alignment)
{
    NSMutableParagraphStyle *paragraph = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [paragraph setAlignment:alignment];
    [paragraph setLineBreakMode:NSLineBreakByTruncatingTail];
    NSDictionary *style = [NSDictionary dictionaryWithObjectsAndKeys:
                           bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size], NSFontAttributeName,
                           rgb(color, 1), NSForegroundColorAttributeName, paragraph, NSParagraphStyleAttributeName, nil];
    CGFloat height = ceil([text sizeWithAttributes:style].height);
    [text drawInRect:NSMakeRect(NSMinX(rect), round(NSMidY(rect) - height / 2), NSWidth(rect), height + 1) withAttributes:style];
}

static void drawButton(NSString *title, NSRect rect, int face, int text)
{
    fillRound(rect, 5, rgb(0x0d0f12, 1));
    fillRound(NSInsetRect(rect, 1, 1), 4, rgb(face, 1));
    drawText(title, rect, 10, YES, text, NSTextAlignmentCenter);
}

@interface vstRack (Actions)
- (void)addWithEvent:(NSEvent *)event;
- (void)openSlot:(int)index;
- (void)bypassSlot:(int)index;
- (void)removeSlot:(int)index;
- (void)moveSlot:(int)index to:(int)place;
@end

@interface vstRackView : NSView
{
    @public
    vstRack *owner;     // non retenu : il contient la vue
    NSArray *slots;     // non retenu : celui du contrôleur
    int      dragged;   // -1 : aucun
    BOOL     moved;     // assez pour que ce ne soit plus un clic
    CGFloat  grabbed, mouse;
}
@end

@implementation vstRackView

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

+ (CGFloat)heightFor:(NSUInteger)count { return kTop + count * (kRow + kGap) + 8 + 24 + 14; }

- (NSRect)rowRect:(int)i    { return NSMakeRect(kSide, kTop + i * (kRow + kGap), kWidth - kSide * 2, kRow); }
- (NSRect)addRect           { return NSMakeRect(kSide, kTop + [slots count] * (kRow + kGap) + 8, 150, 24); }
- (NSRect)bypassIn:(NSRect)row { return NSMakeRect(NSMaxX(row) - 36 - 72, NSMinY(row) + 12, 72, 22); }
- (NSRect)removeIn:(NSRect)row { return NSMakeRect(NSMaxX(row) - 30, NSMinY(row) + 12, 22, 22); }

// Où tomberait la ligne tirée
- (int)target
{
    int place = (int)floor((mouse - grabbed + (kRow + kGap) / 2) / (kRow + kGap)) + dragged;
    return MAX(0, MIN((int)[slots count] - 1, place));
}

- (void)mouseDown:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    dragged = -1;
    moved = NO;
    if (NSPointInRect(p, [self addRect])) { [owner addWithEvent:event]; return; }
    for (int i = 0; i < (int)[slots count]; i++)
    {
        NSRect row = [self rowRect:i];
        if (!NSPointInRect(p, row)) continue;
        if (NSPointInRect(p, [self bypassIn:row])) [owner bypassSlot:i];
        else if (NSPointInRect(p, NSInsetRect([self removeIn:row], -3, -6))) [owner removeSlot:i];
        else
        {
            dragged = i;
            grabbed = mouse = p.y;
        }
        return;
    }
}

- (void)mouseDragged:(NSEvent *)event
{
    if (dragged < 0) return;
    mouse = [self convertPoint:[event locationInWindow] fromView:nil].y;
    if (fabs(mouse - grabbed) > 4) moved = YES;
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event
{
    int from = dragged, to = dragged < 0 ? -1 : [self target];
    dragged = -1;
    [self setNeedsDisplay:YES];
    if (from < 0 || from >= (int)[slots count]) return;
    if (!moved) [owner openSlot:from];
    else if (to != from) [owner moveSlot:from to:to];
}

- (void)drawSlot:(rackSlot *)slot in:(NSRect)row lifted:(BOOL)lifted
{
    if (lifted) fillRound(NSInsetRect(row, -2, -2), 9, rgb(0x4fb7ff, 0.55));
    fillRound(row, 8, rgb(lifted ? 0x2d323a : 0x23272d, 1));
    BOOL ready = ![slot isPlugin] || [slot isReady], bypassed = [slot isBypassed];
    
    for (int i = 0; i < 3; i++) fillRound(NSMakeRect(NSMinX(row) + 13, NSMidY(row) - 6 + i * 5, 14, 2), 1, rgb(0x5a626e, 1)); // la poignée
    CGFloat x = NSMinX(row) + 40, width = NSMinX([self bypassIn:row]) - 10 - x;
    drawText([slot title], NSMakeRect(x, NSMinY(row) + 5, width, 20), 13, YES, ready && !bypassed ? 0xf2f4f7 : 0x7b838e, NSTextAlignmentLeft);
    drawText([slot details], NSMakeRect(x, NSMinY(row) + 24, width, 16), 10, NO, ready ? 0x8d95a0 : 0xffc83d, NSTextAlignmentLeft);
    
    drawButton(L(@"BYPASS"), [self bypassIn:row], bypassed ? 0xffc83d : ready ? 0x31363e : 0x282c33, bypassed ? 0x101214 : ready ? 0xa9b0ba : 0x5a626e);
    NSRect cross = NSInsetRect([self removeIn:row], 7, 7);
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path moveToPoint:NSMakePoint(NSMinX(cross), NSMinY(cross))];
    [path lineToPoint:NSMakePoint(NSMaxX(cross), NSMaxY(cross))];
    [path moveToPoint:NSMakePoint(NSMaxX(cross), NSMinY(cross))];
    [path lineToPoint:NSMakePoint(NSMinX(cross), NSMaxY(cross))];
    [path setLineWidth:1.5];
    [rgb(0x7b838e, 1) set];
    [path stroke];
}

- (void)drawRect:(NSRect)dirty
{
    [rgb(0x15181c, 1) set];
    NSRectFill([self bounds]);
    drawText(L(@"The music goes through these effects, from top to bottom."), NSMakeRect(kSide, 10, kWidth - kSide * 2, 20), 11, NO, 0x8d95a0, NSTextAlignmentLeft);
    
    int count = (int)[slots count], to = dragged >= 0 && moved ? [self target] : -1;
    for (int i = 0; i < count; i++)
    {
        if (to >= 0 && i == dragged) continue;
        int place = i;
        if (to >= 0 && i > dragged && i <= to) place--; // les autres font de la place
        if (to >= 0 && i < dragged && i >= to) place++;
        [self drawSlot:[slots objectAtIndex:i] in:[self rowRect:place] lifted:NO];
    }
    if (to >= 0)
    {
        NSRect row = [self rowRect:dragged];
        row.origin.y = MAX(kTop - 8, MIN(NSMinY([self rowRect:count - 1]) + 8, NSMinY(row) + mouse - grabbed));
        [self drawSlot:[slots objectAtIndex:dragged] in:row lifted:YES];
    }
    BOOL full = count >= CHAIN_MOST;
    drawButton(L(@"ADD AN EFFECT"), [self addRect], full ? 0x282c33 : 0x31363e, full ? 0x5a626e : 0xd6dae0);
}

@end

// ---------------------------------------------------------------------------
@implementation vstRack

// kStarting : les plugins qui viennent d'arriver. kLoading : celui qui démarre à cet instant. S'ils sont encore là au lancement, KSS-X a planté.
static NSString * const kSlots = @"rackSlots", * const kStarting = @"rackStarting", * const kLoading = @"rackLoading";

+ (void)installWithEngine:(kssObject *)engine
{
    if (shared) return;
    rackEngine = engine;
    shared = [[vstRack alloc] init];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:shared selector:@selector(quitting:) name:NSApplicationWillTerminateNotification object:nil];
    [center addObserver:shared selector:@selector(keepSettings) name:NSApplicationDidResignActiveNotification object:nil];
    [center addObserver:shared selector:@selector(redraw) name:rackChanged object:nil];
    [shared performSelector:@selector(begin) withObject:nil afterDelay:0]; // le menu principal n'est pas toujours prêt avant
}

+ (void)reopen:(NSArray *)names
{
    if ([names containsObject:@"vstRack"]) [shared showWindow:nil];
    NSArray *copy = [[names copy] autorelease];
    [shared performSelector:@selector(reopenPlugins:) withObject:copy afterDelay:0.1]; // une fois les plugins chargés
}

- (void)reopenPlugins:(NSArray *)names
{
    for (rackSlot *slot in slots)
        if ([slot isPlugin] && [slot isReady] && [names containsObject:[@"plugin-" stringByAppendingString:slot->uid]]) [slot showWindow];
}

- (id)init
{
    NSWindow *window = [[[NSWindow alloc] initWithContentRect:NSMakeRect(240, 240, kWidth, [vstRackView heightFor:2])
                                                    styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
                                                      backing:NSBackingStoreBuffered
                                                        defer:YES] autorelease];
    self = [super initWithWindow:window];
    if (self)
    {
        slots = [[NSMutableArray alloc] init];
        [self setShouldCascadeWindows:NO];
        view = [[[vstRackView alloc] initWithFrame:NSMakeRect(0, 0, kWidth, [vstRackView heightFor:2])] autorelease];
        view->owner = self;
        view->slots = slots;
        view->dragged = -1;
        [window setTitle:L(@"Effects Rack")];
        [window setReleasedWhenClosed:NO];
        [window setContentView:view];
        [window setBackgroundColor:rgb(0x15181c, 1)];
        [window setDelegate:self];
#ifdef __APPLE__
        [window setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]];
        [window setTitlebarAppearsTransparent:YES];
#endif
        [window center];
        [window setFrameAutosaveName:@"vstRack"];
        
        // L'égaliseur et la réverbération tout de suite : le son est bon dès la première note. Les plugins viennent dans begin.
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        NSArray *records = [defaults arrayForKey:kSlots];
        for (NSDictionary *record in records)
        {
            rackSlot *slot = [rackSlot slotFromRecord:record];
            if (slot && [slots count] < CHAIN_MOST && !([slot isPlugin] == NO && [self slotOfKind:slot->kind])) [slots addObject:slot];
        }
        if (records == nil) // la première fois : l'ordre des versions d'avant
        {
            [slots addObject:[rackSlot slotOfKind:ChainEQ]];
            [slots addObject:[rackSlot slotOfKind:ChainReverb]];
            [self adoptOldPlugin];
        }
        [self wire];
        [self layout];
    }
    return self;
}

// Le plugin VST3 choisi avant le rack garde sa place au bout, et ses réglages
- (void)adoptOldPlugin
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *old = [defaults stringForKey:@"vstPath"];
    NSData *cid = [defaults dataForKey:@"vstClass"];
    if (old == nil || [cid length] != 16) return;
    rackSlot *slot = [rackSlot slotOfKind:ChainVST];
    slot->path = [old copy];
    slot->classId = [cid copy];
    slot->name = [[[old lastPathComponent] stringByDeletingPathExtension] copy];
    slot->bypassed = [defaults boolForKey:@"vstBypass"];
    [slots addObject:slot];
}

- (void)begin
{
    NSMenu *menu = [NSApp windowsMenu];
    if (menu == nil) menu = [[[NSApp mainMenu] itemAtIndex:0] submenu];
    NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:L(@"Effects Rack") action:@selector(toggle:) keyEquivalent:@"4"] autorelease];
    [item setTarget:self];
    NSInteger bay = [menu indexOfItemWithTitle:L(@"Patchbay")];
    if (bay >= 0) [menu insertItem:item atIndex:bay + 1];
    else [menu addItem:item];
    
    // Un plugin a fait planter KSS-X en arrivant : on ne recommence pas sans qu'on le demande
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *loading = [defaults stringForKey:kLoading];
    NSArray *guilty = loading ? [NSArray arrayWithObject:loading] : [defaults arrayForKey:kStarting];
    [defaults removeObjectForKey:kLoading];
    [defaults removeObjectForKey:kStarting];
    for (rackSlot *slot in slots)
    {
        if (![slot isPlugin]) continue;
        if ([guilty containsObject:slot->uid]) slot->held = YES;
        if (slot->held) change_text(&slot->problem, L(@"KSS-X closed unexpectedly while this plugin was starting. It is not loaded until you ask for it."));
        else [self loadSlot:slot];
    }
    [self wire];
    [self save];
    if ([guilty count]) [self showWindow:nil];
    
    timer = [NSTimer timerWithTimeInterval:1.0 / 20 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
}

- (void)tick:(NSTimer *)sender
{
    for (rackSlot *slot in slots) if (slot->vst) VST_idle(slot->vst);
}

- (void)toggle:(id)sender
{
    if ([[self window] isVisible]) [[self window] close];
    else [self showWindow:nil];
}

- (void)windowWillClose:(NSNotification *)notification { [self keepSettings]; }

- (void)quitting:(NSNotification *)notification
{
    [self keepSettings];
    [timer invalidate];
    timer = nil;
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kStarting];
    NSArray *all = [NSArray arrayWithArray:slots];
    change(^{ live.count = 0; });
    for (rackSlot *slot in all) if ([slot isPlugin]) [slot unload];
}

- (void)redraw { [view setNeedsDisplay:YES]; }

- (void)layout // la hauteur suit le nombre d'effets ; le coin en haut à gauche ne bouge pas
{
    NSWindow *window = [self window];
    CGFloat height = [vstRackView heightFor:[slots count]];
    if (height != NSHeight([view frame]))
    {
        NSRect frame = [window frame], fresh = [window frameRectForContentRect:NSMakeRect(0, 0, kWidth, height)];
        fresh.origin = NSMakePoint(NSMinX(frame), NSMaxY(frame) - fresh.size.height);
        [window setFrame:fresh display:YES];
    }
    [self redraw];
}

#pragma mark La chaîne

- (rackSlot *)slotOfKind:(ChainKind)kind
{
    for (rackSlot *slot in slots) if (slot->kind == kind) return slot;
    return nil;
}

// La chaîne telle qu'elle est dans le rack. Les plugins absents n'y sont pas.
- (void)wire
{
    CHAIN_SLOT fresh[CHAIN_MOST];
    memset(fresh, 0, sizeof(fresh));
    int count = 0;
    for (rackSlot *slot in slots)
    {
        CHAIN_UNIT *unit = [slot isPlugin] ? slot->unit : [rackEngine rackUnit:slot->kind];
        if (unit == NULL && slot->vst == NULL) continue;
        int on = slot->kind == ChainEQ || !slot->bypassed;
        fresh[count++] = (CHAIN_SLOT){ slot->kind, unit, slot->vst, on, on ? 1.0f : 0.0f };
    }
    const CHAIN_SLOT *from = fresh;
    change(^{ memcpy(live.slots, from, sizeof(live.slots)); live.count = count; });
    [[NSNotificationCenter defaultCenter] postNotificationName:rackChanged object:nil];
}

- (void)save
{
    NSMutableArray *records = [NSMutableArray array];
    for (rackSlot *slot in slots) [records addObject:[slot record]];
    [[NSUserDefaults standardUserDefaults] setObject:records forKey:kSlots];
}

- (void)keepSettings
{
    for (rackSlot *slot in slots) [slot keepSettings];
}

// Si KSS-X plante maintenant ou dans les secondes qui viennent, begin le saura au prochain lancement
- (void)loadSlot:(rackSlot *)slot
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(started) object:nil];
    NSArray *starting = [defaults arrayForKey:kStarting];
    slot->held = NO;
    [defaults setObject:slot->uid forKey:kLoading];
    [defaults synchronize];
    [slot load];
    [defaults removeObjectForKey:kLoading];
    if ([slot isReady]) [defaults setObject:[(starting ?: [NSArray array]) arrayByAddingObject:slot->uid] forKey:kStarting];
    [defaults synchronize];
    [self performSelector:@selector(started) withObject:nil afterDelay:5];
}

- (void)started { [[NSUserDefaults standardUserDefaults] removeObjectForKey:kStarting]; }

#pragma mark Les gestes

- (void)alert:(rackSlot *)slot
{
    [darkAlert runWithTitle:[NSString stringWithFormat:L(@"%@ can't be used"), [slot title]] message:slot->problem ?: @"" notes:nil
                    buttons:[NSArray arrayWithObject:L(@"OK")]];
    [[self window] makeKeyAndOrderFront:nil];
}

- (void)openSlot:(int)index
{
    rackSlot *slot = [slots objectAtIndex:index];
    if (![slot isPlugin]) { [(id)[NSApp delegate] showEffects]; return; }
    if (![slot isReady])
    {
        // Pourquoi il n'est pas là, et un nouvel essai si on veut
        if ([darkAlert runWithTitle:[NSString stringWithFormat:L(@"%@ is not loaded"), [slot title]] message:slot->problem ?: @"" notes:nil
                            buttons:[NSArray arrayWithObjects:L(@"Try Again"), L(@"Cancel"), nil]] != 0) return;
        [self loadSlot:slot];
        if (![slot isReady]) { [self alert:slot]; return; }
        [self wire];
        [self save];
    }
    [slot showWindow];
}

- (void)bypassSlot:(int)index
{
    rackSlot *slot = [slots objectAtIndex:index];
    if (slot->kind == ChainEQ) { [(id)[NSApp delegate] toggleEqualizerBypass]; return; } // il prévient avec rackChanged
    if ([slot isPlugin] && ![slot isReady]) return;
    slot->bypassed = !slot->bypassed;
    if (slot->vst) VST_set_on(slot->vst, !slot->bypassed, 0);
    CHAIN_UNIT *unit = [slot isPlugin] ? slot->unit : [rackEngine rackUnit:slot->kind];
    for (int i = 0; i < live.count; i++) if (unit && live.slots[i].unit == unit) live.slots[i].on = !slot->bypassed; // un court fondu
    [self save];
    [[NSNotificationCenter defaultCenter] postNotificationName:rackChanged object:nil];
}

- (void)removeSlot:(int)index
{
    rackSlot *slot = [[[slots objectAtIndex:index] retain] autorelease];
    [slot keepSettings];
    [slots removeObjectAtIndex:index];
    [self wire];
    if ([slot isPlugin])
    {
        [slot unload];
        [[NSFileManager defaultManager] removeItemAtPath:settingsFile(slot->uid) error:NULL];
        [NSWindow removeFrameUsingName:[@"plugin-" stringByAppendingString:slot->uid]];
    }
    [self save];
    [self layout];
}

- (void)moveSlot:(int)index to:(int)place
{
    rackSlot *slot = [[slots objectAtIndex:index] retain];
    [slots removeObjectAtIndex:index];
    [slots insertObject:slot atIndex:place];
    [slot release];
    [self wire];
    [self save];
}

- (void)addSlot:(rackSlot *)slot
{
    if ([slots count] >= CHAIN_MOST) return;
    if ([slot isPlugin])
    {
        [self loadSlot:slot];
        if (![slot isReady]) { [self alert:slot]; return; }
    }
    [slots addObject:slot];
    [self wire];
    [self save];
    [self layout];
    if ([slot isPlugin]) [slot showWindow];
}

#pragma mark Le menu

- (void)pick:(id)sender { picked = [sender tag]; }

static NSMenuItem *addItem(NSMenu *menu, id target, NSString *title, NSInteger tag)
{
    NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:title action:tag < 0 ? NULL : @selector(pick:) keyEquivalent:@""] autorelease];
    [item setTarget:tag < 0 ? nil : target];
    [item setTag:tag];
    if (tag < 0) [item setEnabled:NO];
    [menu addItem:item];
    return item;
}

- (NSInteger)runMenu:(NSMenu *)menu event:(NSEvent *)event
{
    picked = -1;
    [NSMenu popUpContextMenu:menu withEvent:event forView:view]; // revient une fois le menu refermé
    return picked;
}

// Les .vst3 des deux dossiers habituels, rangés par nom
static NSArray *installedVst(void)
{
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *root in [NSArray arrayWithObjects:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Audio/Plug-Ins/VST3"],
                                                     @"/Library/Audio/Plug-Ins/VST3", nil])
    {
        NSDirectoryEnumerator *files = [[NSFileManager defaultManager] enumeratorAtPath:root];
        for (NSString *file in files)
        {
            if ([[[file pathExtension] lowercaseString] isEqualToString:@"vst3"])
            {
                [found addObject:[root stringByAppendingPathComponent:file]];
                [files skipDescendents];
            }
            else if ([[file pathComponents] count] > 4) [files skipDescendents];
        }
    }
    return [found sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
        return [[a lastPathComponent] caseInsensitiveCompare:[b lastPathComponent]];
    }];
}

// Les Audio Units du Mac qui transforment du son, celles d'Apple comprises : des emplacements prêts à charger, rangés par éditeur puis par nom
static NSArray *installedUnits(void)
{
    NSMutableArray *found = [NSMutableArray array];
    const OSType types[2] = { kAudioUnitType_Effect, kAudioUnitType_MusicEffect };
    for (int t = 0; t < 2; t++)
    {
        AudioComponentDescription any = { types[t], 0, 0, 0, 0 };
        for (AudioComponent one = NULL; (one = AudioComponentFindNext(one, &any)); )
        {
            CFStringRef full = NULL;
            AudioComponentDescription which;
            if (AudioComponentCopyName(one, &full) != noErr || full == NULL) continue;
            if (AudioComponentGetDescription(one, &which) == noErr)
            {
                // « Éditeur: Nom »
                NSString *text = (__bridge NSString *)full;
                NSRange colon = [text rangeOfString:@":"];
                rackSlot *slot = [rackSlot slotOfKind:ChainAU];
                NSCharacterSet *spaces = [NSCharacterSet whitespaceCharacterSet];
                slot->name  = [[(colon.location == NSNotFound ? text : [text substringFromIndex:colon.location + 1]) stringByTrimmingCharactersInSet:spaces] copy];
                slot->maker = [[(colon.location == NSNotFound ? @"" : [text substringToIndex:colon.location]) stringByTrimmingCharactersInSet:spaces] copy];
                slot->which = which;
                slot->which.componentFlags = slot->which.componentFlagsMask = 0;
                [found addObject:slot];
            }
            CFRelease(full);
        }
    }
    return [found sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
        NSComparisonResult makers = [((rackSlot *)a)->maker caseInsensitiveCompare:((rackSlot *)b)->maker];
        return makers != NSOrderedSame ? makers : [((rackSlot *)a)->name caseInsensitiveCompare:((rackSlot *)b)->name];
    }];
}

- (void)addWithEvent:(NSEvent *)event
{
    if ([slots count] >= CHAIN_MOST) { NSBeep(); return; }
    enum { ItemEQ = 0, ItemReverb = 1, ItemFile = 2, ItemUnit = 1000, ItemVst = 100000 };
    NSArray *units = installedUnits(), *files = installedVst();
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    [menu setAutoenablesItems:NO];
    if (![self slotOfKind:ChainEQ])     addItem(menu, self, L(@"Equalizer"), ItemEQ);
    if (![self slotOfKind:ChainReverb]) addItem(menu, self, L(@"Reverb|rack"), ItemReverb);
    if ([[menu itemArray] count]) [menu addItem:[NSMenuItem separatorItem]];
    
    // Audio Units : un sous-menu par éditeur
    NSMenu *all = [[[NSMenu alloc] initWithTitle:@"Audio Unit"] autorelease], *makers = nil;
    NSString *last = nil;
    NSInteger number = ItemUnit;
    for (rackSlot *slot in units)
    {
        if (last == nil || [last caseInsensitiveCompare:slot->maker] != NSOrderedSame)
        {
            last = slot->maker;
            makers = [[[NSMenu alloc] initWithTitle:last] autorelease];
            [all setSubmenu:makers forItem:addItem(all, self, [last length] ? last : @"?", 0)];
        }
        addItem(makers, self, slot->name, number++);
    }
    if ([units count] == 0) addItem(all, nil, L(@"No plugin on this Mac"), -1);
    [menu setSubmenu:all forItem:addItem(menu, self, @"Audio Unit", 0)];
    
    NSMenu *vst = [[[NSMenu alloc] initWithTitle:@"VST3"] autorelease];
    number = ItemVst;
    for (NSString *file in files) addItem(vst, self, [[file lastPathComponent] stringByDeletingPathExtension], number++);
    if ([files count] == 0) addItem(vst, nil, L(@"No plugin on this Mac"), -1);
    [vst addItem:[NSMenuItem separatorItem]];
    addItem(vst, self, L(@"Choose a File…"), ItemFile);
    [menu setSubmenu:vst forItem:addItem(menu, self, @"VST3", 0)];
    
    NSInteger choice = [self runMenu:menu event:event];
    if (choice < 0) return;
    if (choice == ItemEQ || choice == ItemReverb)
    {
        ChainKind kind = choice == ItemEQ ? ChainEQ : ChainReverb;
        if (![self slotOfKind:kind]) [self addSlot:[rackSlot slotOfKind:kind]];
    }
    // Au tour suivant : le clic doit être fini avant d'ouvrir un panneau
    else if (choice == ItemFile) [self performSelector:@selector(chooseFile:) withObject:event afterDelay:0];
    else if (choice >= ItemVst) [self addVst:[files objectAtIndex:choice - ItemVst] event:event];
    else if (choice >= ItemUnit) [self addSlot:[units objectAtIndex:choice - ItemUnit]];
}

- (void)chooseFile:(NSEvent *)event
{
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:L(@"Open a VST3 Plugin")];
    [panel setAllowedFileTypes:[NSArray arrayWithObject:@"vst3"]];
    NSString *file = runPanel(panel, @"folder.vst") == NSModalResponseOK ? [[panel URL] path] : nil;
    [[self window] makeKeyAndOrderFront:nil];
    if (file) [self addVst:file event:event];
}

- (void)addVst:(NSString *)file event:(NSEvent *)event
{
    rackSlot *slot = [rackSlot slotOfKind:ChainVST];
    slot->path = [file copy];
    slot->name = [[[file lastPathComponent] stringByDeletingPathExtension] copy];
    
    // Le fichier s'ouvre ici : s'il plante, le prochain lancement n'en saura rien, puisqu'il n'est pas encore dans le rack
    VSTERROR error = VstOk;
    char detail[512];
    VST_CLASS effects[128];
    VST_MODULE *module = VST_open([file fileSystemRepresentation], &error, detail, sizeof(detail));
    int count = module ? VST_effects(module, effects, 128) : 0, chosen = 0;
    if (count == 0)
    {
        change_text(&slot->problem, textFor(module ? VstNoEffect : error, detail));
        [self alert:slot];
        return;
    }
    if (count > 1) // certains fichiers contiennent plusieurs effets
    {
        NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
        for (int i = 0; i < count; i++) addItem(menu, self, [NSString stringWithUTF8String:effects[i].name] ?: @"?", i);
        chosen = (int)[self runMenu:menu event:event];
        if (chosen < 0 || chosen >= count) return;
    }
    slot->classId = [[NSData alloc] initWithBytes:effects[chosen].id length:16];
    NSString *title = [NSString stringWithUTF8String:effects[chosen].name];
    if ([title length]) change_text(&slot->name, title);
    slot->maker = [[NSString stringWithUTF8String:effects[chosen].vendor] copy];
    [self addSlot:slot];
}

#pragma mark Pour les exports

+ (BOOL)works:(ChainKind)kind
{
    rackSlot *slot = [shared slotOfKind:kind];
    return slot && !slot->bypassed;
}

+ (NSArray *)snapshot
{
    NSMutableArray *all = [NSMutableArray array];
    for (rackSlot *slot in shared ? shared->slots : nil)
    {
        if (slot->bypassed || ([slot isPlugin] && ![slot isReady])) continue;
        NSMutableDictionary *one = [NSMutableDictionary dictionaryWithDictionary:[slot record]];
        NSData *state = [slot isPlugin] ? [slot state] : nil;
        if (state) [one setObject:state forKey:@"state"];
        [all addObject:one];
    }
    return all;
}

static void onMain(void (^work)(void)) // un plugin naît et meurt sur le fil principal
{
    if ([NSThread isMainThread]) work();
    else dispatch_sync(dispatch_get_main_queue(), work);
}

+ (CHAIN *)chainForSnapshot:(NSArray *)snapshot rate:(double)rate
{
    CHAIN *chain = calloc(1, sizeof(*chain));
    if (chain == NULL) return NULL;
    __block BOOL ok = YES;
    onMain(^{
        for (NSDictionary *one in snapshot)
        {
            rackSlot *slot = [rackSlot slotFromRecord:one];
            if (slot == nil || chain->count >= CHAIN_MOST) continue;
            NSData *state = [one objectForKey:@"state"];
            CHAIN_SLOT *place = &chain->slots[chain->count];
            if (slot->kind == ChainVST)
            {
                VST_MODULE *module = VST_open([slot->path fileSystemRepresentation], NULL, NULL, 0);
                place->vst = module ? VST_new(module, [slot->classId bytes], rate, 1, NULL) : NULL;
                if (state) VST_set_state(place->vst, [state bytes], (int)[state length]);
                VST_set_on(place->vst, 1, 1);
            }
            else
            {
                place->unit = CHAIN_new_unit(slot->kind, &slot->which, rate, YES);
                if (state) CHAIN_set_unit_state(place->unit, state);
            }
            place->kind = slot->kind;
            place->on = 1;
            place->mix = 1;
            if (place->unit == NULL && place->vst == NULL) { ok = NO; break; }
            chain->count++;
        }
    });
    if (ok) return chain;
    [vstRack giveBack:chain];
    return NULL;
}

+ (AudioUnit)unitOf:(ChainKind)kind in:(CHAIN *)chain
{
    for (int i = 0; chain && i < chain->count; i++) if (chain->slots[i].kind == kind && chain->slots[i].unit) return chain->slots[i].unit->unit;
    return NULL;
}

+ (void)giveBack:(CHAIN *)chain
{
    if (chain == NULL) return;
    onMain(^{
        for (int i = 0; i < chain->count; i++)
        {
            CHAIN_delete_unit(chain->slots[i].unit);
            VST_delete(chain->slots[i].vst);
        }
    });
    free(chain);
}

@end
