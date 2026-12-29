#import "preferencesController.h"
#import "AUDIOToolbox.h"
#import "waveDrag.h"
#import "localized.h"

// Les méthodes de mainMenu utilisées ici
@interface NSObject (preferencesCoordinator)
- (NSInteger)getVdpSpeed;
- (void)setVdpSpeed:(NSInteger)vdpSpeed;
- (NSInteger)defaultPlayTime;
- (void)setDefaultPlayTime:(NSInteger)time;
- (void)resetTime;
@end

static NSString * const kUpdateKey = @"AllowAutoUpdate";
static NSString * const kFallsKey = @"EQ_SpectrumFalls"; // lu par equalizer.m ; absent : le spectre se fige en pause
static NSString * const kKeepsKey = @"patchKeepsSound"; // lu par patchBay.m ; absent : l'instrument vient avec le câble

// 0 : la vitesse voulue par le fichier
enum { kSpeeds = 7 };
static const int kSpeed[kSpeeds] = { 0, 60, 50, 40, 30, 20, 10 };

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
    return [NSDictionary dictionaryWithObjectsAndKeys:
            bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size], NSFontAttributeName,
            rgb(color, 1), NSForegroundColorAttributeName, nil];
}

static void drawButton(NSRect r, NSString *title, BOOL lit, int color, BOOL down)
{
    fillRound(r, 5, rgb(0x0d0f12, 1));
    fillRound(NSInsetRect(r, 1, 1), 4, rgb(lit ? color : 0x31363e, down ? 0.6 : 1));
    NSDictionary *style = textStyle(10, YES, lit ? 0x101214 : 0xa9b0ba);
    NSSize size = [title sizeWithAttributes:style];
    [title drawAtPoint:NSMakePoint(round(NSMidX(r) - size.width / 2), round(NSMidY(r) - size.height / 2)) withAttributes:style];
}

// ---------------------------------------------------------------------------
// Le contenu de la fenêtre (vue retournée : y descend)
// ---------------------------------------------------------------------------
enum { ButtonNone = -1, ButtonUpdate = kSpeeds, ButtonFreeze, ButtonFollow, ButtonVoice, ButtonCount = ButtonVoice + VoiceOptionCount }; // de 0 à 6 : les vitesses

static const CGFloat kViewW = 480, kViewH = 428, kMargin = 14, kMiscY = 117, kVoicesY = 323;

@interface preferencesView : NSView
{
    preferencesController *owner; // non retenu : il contient la vue
    NSTextField *timeField;
    int  pressed;   // bouton tenu
    BOOL inside;    // la souris est toujours dessus
}
- (id)initWithOwner:(preferencesController *)anOwner;
- (void)refresh;
@end

@implementation preferencesView

- (id)initWithOwner:(preferencesController *)anOwner
{
    self = [super initWithFrame:NSMakeRect(0, 0, kViewW, kViewH)];
    if (self)
    {
        owner = anOwner;
        pressed = ButtonNone;
        
        timeField = [[[NSTextField alloc] initWithFrame:NSInsetRect([self timeRect], 6, 4)] autorelease];
        [timeField setBordered:NO];
        [timeField setBezeled:NO];
        [timeField setDrawsBackground:YES];
        [timeField setBackgroundColor:rgb(0x0d0f12, 1)];
        [timeField setTextColor:rgb(0x3ddc84, 1)];
        [timeField setFont:[NSFont boldSystemFontOfSize:13]];
        [timeField setAlignment:NSTextAlignmentCenter];
        [timeField setFocusRingType:NSFocusRingTypeNone];
        [timeField setDelegate:(id)self];
        [self addSubview:timeField];
        [self refresh];
    }
    return self;
}

- (void)dealloc
{
    [timeField setDelegate:nil];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

- (NSRect)rectOfButton:(int)button
{
    if (button == ButtonUpdate) return NSMakeRect(kViewW - kMargin - 13 - 76, kMiscY + 60, 76, 24);
    if (button == ButtonFreeze) return NSMakeRect(kViewW - kMargin - 13 - 76, kMiscY + 107, 76, 24);
    if (button == ButtonFollow) return NSMakeRect(kViewW - kMargin - 13 - 76, kMiscY + 154, 76, 24);
    if (button >= ButtonVoice)
    {
        CGFloat wide = (kViewW - kMargin * 2 - 26 + 6) / VoiceOptionCount;
        return NSMakeRect(kMargin + 13 + round((button - ButtonVoice) * wide), kVoicesY + 52, round(wide) - 6, 26);
    }
    CGFloat step = (kViewW - kMargin * 2 - 26 + 6) / kSpeeds;
    return NSMakeRect(kMargin + 13 + round(button * step), 66, round(step) - 6, 26);
}

- (NSRect)timeRect { return NSMakeRect(kViewW - kMargin - 13 - 76, kMiscY + 14, 76, 25); }

// Relit tout : la question posée au premier lancement change aussi un de ces réglages
- (void)refresh
{
    int time = (int)[[owner coordinator] defaultPlayTime];
    [timeField setStringValue:[NSString stringWithFormat:@"%d:%02d:%02d", time / 3600, time / 60 % 60, time % 60]];
    [self setNeedsDisplay:YES];
}

#pragma mark Durée par défaut

- (void)controlTextDidEndEditing:(NSNotification *)notification
{
    AUDIOToolbox *tools = [[AUDIOToolbox alloc] init];
    NSInteger time = [tools timeDecomp:[timeField stringValue]];
    [tools release];
    
    // Zéro ou du texte : tous les morceaux passeraient au suivant aussitôt. On garde la durée d'avant.
    if (time > 0 && time < 100 * 3600 && time != [[owner coordinator] defaultPlayTime]) [[owner coordinator] setDefaultPlayTime:time];
    [self refresh];
}

// Entrée valide et rend le clavier ; Échap abandonne
- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command
{
    if (command == @selector(cancelOperation:)) [textView setString:@""]; // vide : la durée d'avant revient
    else if (command != @selector(insertNewline:)) return NO;
    [[self window] makeFirstResponder:self];
    return YES;
}

#pragma mark Souris

- (int)buttonAt:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    for (int b = 0; b < ButtonCount; b++) if (NSPointInRect(p, [self rectOfButton:b])) return b;
    return ButtonNone;
}

- (void)mouseDown:(NSEvent *)event
{
    [[self window] makeFirstResponder:self]; // termine la saisie de la durée
    pressed = [self buttonAt:event];
    inside = YES;
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)event
{
    BOOL now = [self buttonAt:event] == pressed;
    if (pressed == ButtonNone || now == inside) return;
    inside = now;
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event
{
    int button = pressed;
    pressed = ButtonNone;
    [self setNeedsDisplay:YES];
    if (button == ButtonNone || [self buttonAt:event] != button) return;
    
    if (button == ButtonUpdate || button == ButtonFreeze || button == ButtonFollow)
    {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        NSString *key = button == ButtonUpdate ? kUpdateKey : button == ButtonFreeze ? kFallsKey : kKeepsKey;
        [defaults setBool:![defaults boolForKey:key] forKey:key];
    }
    else if (button >= ButtonVoice)
    {
        VoiceOption option = (VoiceOption)(button - ButtonVoice);
        [waveDrag setKeeps:![waveDrag keeps:option] option:option];
    }
    else if (kSpeed[button] != [[owner coordinator] getVdpSpeed]) // le moteur relance le morceau : pas pour rien
    {
        [[owner coordinator] setVdpSpeed:kSpeed[button]];
        [[owner coordinator] resetTime];
    }
}

#pragma mark Dessin

- (void)drawTitle:(NSString *)title help:(NSString *)help y:(CGFloat)y
{
    [title drawAtPoint:NSMakePoint(kMargin + 13, y) withAttributes:textStyle(13, YES, 0xf2f4f7)];
    [help drawAtPoint:NSMakePoint(kMargin + 13, y + 18) withAttributes:textStyle(11, NO, 0x8d95a0)];
}

- (void)drawRect:(NSRect)dirty
{
    CGFloat panelW = kViewW - kMargin * 2;
    [rgb(0x15181c, 1) set];
    NSRectFill([self bounds]);
    fillRound(NSMakeRect(kMargin, kMargin, panelW, 91), 8, rgb(0x23272d, 1));
    fillRound(NSMakeRect(kMargin, kMiscY, panelW, 194), 8, rgb(0x23272d, 1));
    
    [self drawTitle:L(@"VDP speed") help:L(@"Auto follows the file: 60 Hz, or 50 Hz for PAL. A change restarts the song.") y:kMargin + 10];
    NSInteger speed = [[owner coordinator] getVdpSpeed];
    for (int i = 0; i < kSpeeds; i++)
        drawButton([self rectOfButton:i], i ? [NSString stringWithFormat:@"%d Hz", kSpeed[i]] : L(@"AUTO"),
                   kSpeed[i] == speed, 0xd6dae0, pressed == i && inside);
    
    [self drawTitle:L(@"Default play time") help:L(@"For music opened without a playlist (h:mm:ss)") y:kMiscY + 10];
    fillRound([self timeRect], 5, rgb(0x0d0f12, 1));
    [rgb(0x15181c, 1) set];
    NSRectFill(NSMakeRect(kMargin + 13, kMiscY + 49, panelW - 26, 1));
    NSRectFill(NSMakeRect(kMargin + 13, kMiscY + 96, panelW - 26, 1));
    NSRectFill(NSMakeRect(kMargin + 13, kMiscY + 143, panelW - 26, 1));
    
    BOOL update = [[NSUserDefaults standardUserDefaults] boolForKey:kUpdateKey];
    [self drawTitle:L(@"Automatic update check") help:L(@"Looks for a new version of KSS-X at launch") y:kMiscY + 56];
    drawButton([self rectOfButton:ButtonUpdate], update ? L(@"ON|setting") : L(@"OFF|setting"), update, 0x3ddc84, pressed == ButtonUpdate && inside);
    
    BOOL freeze = ![[NSUserDefaults standardUserDefaults] boolForKey:kFallsKey];
    [self drawTitle:L(@"Freeze the equalizer spectrum") help:L(@"When paused, the last image stays on screen") y:kMiscY + 103];
    drawButton([self rectOfButton:ButtonFreeze], freeze ? L(@"ON|setting") : L(@"OFF|setting"), freeze, 0x3ddc84, pressed == ButtonFreeze && inside);
    
    BOOL follow = ![[NSUserDefaults standardUserDefaults] boolForKey:kKeepsKey];
    [self drawTitle:L(@"Patchbay: follow the instrument") help:L(@"A new cable from an FM track also brings its instrument") y:kMiscY + 150];
    drawButton([self rectOfButton:ButtonFollow], follow ? L(@"ON|setting") : L(@"OFF|setting"), follow, 0x3ddc84, pressed == ButtonFollow && inside);
    
    static NSString * const names[VoiceOptionCount] = { @"VOLUME", @"PAN", @"EQ", @"REVERB", @"FADE OUT" };
    fillRound(NSMakeRect(kMargin, kVoicesY, panelW, 91), 8, rgb(0x23272d, 1));
    [self drawTitle:L(@"Separate voices") help:L(@"Option-drag a song to get one WAV per voice. Choose what they keep:") y:kVoicesY + 10];
    for (int i = 0; i < VoiceOptionCount; i++)
        drawButton([self rectOfButton:ButtonVoice + i], L(names[i]), [waveDrag keeps:(VoiceOption)i], 0x3ddc84, pressed == ButtonVoice + i && inside);
}

@end

// ---------------------------------------------------------------------------
@implementation preferencesController

- (instancetype)initWithWindowNibName:(NSString *)nibName coordinator:(id)coordinator
{
    NSWindow *window = [[[NSWindow alloc] initWithContentRect:NSMakeRect(200, 200, kViewW, kViewH)
                                                    styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                                      backing:NSBackingStoreBuffered
                                                        defer:YES] autorelease];
    self = [super initWithWindow:window];
    if (self)
    {
        self.coordinator = coordinator;
        [self setShouldCascadeWindows:NO];
        view = [[[preferencesView alloc] initWithOwner:self] autorelease];
        [window setTitle:L(@"Preferences")];
        [window setReleasedWhenClosed:NO];
        [window setContentView:view];
        [window setInitialFirstResponder:view];
        [window setBackgroundColor:rgb(0x15181c, 1)];
#ifdef __APPLE__
        [window setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]];
        [window setTitlebarAppearsTransparent:YES];
#endif
        [window center];
        [window setFrameAutosaveName:@"preferencesWindow"];
        
        // La position est retrouvée, mais la taille enregistrée peut dater d'une version avec moins de réglages
        NSRect old = [window frame], frame = [window frameRectForContentRect:NSMakeRect(0, 0, kViewW, kViewH)];
        frame.origin = NSMakePoint(old.origin.x, NSMaxY(old) - frame.size.height);
        [window setFrame:frame display:NO];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(closing:) name:NSWindowWillCloseNotification object:window];
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [super dealloc];
}

- (void)showWindow:(id)sender
{
    [view refresh];
    [super showWindow:sender];
}

// Une durée tapée sans valider compte aussi
- (void)closing:(NSNotification *)notification
{
    [[self window] makeFirstResponder:view];
}

@end
