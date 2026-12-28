#import "kssPlayer.h"
#import "KSSArchive.h"
#import "mixingDesk.h"
#import <MediaPlayer/MediaPlayer.h>

// ---------------------------------------------------------------------------
// Couleurs et outils, les mêmes que ceux de la table de mixage
// ---------------------------------------------------------------------------
enum {
    kBack   = 0x15181c, kPanel = 0x23272d, kDark = 0x0d0f12, kButton = 0x31363e,
    kText   = 0xf2f4f7, kSoft  = 0xa9b0ba, kGreen = 0x3ddc84, kAmber = 0xffc83d
};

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
    [paragraph setLineBreakMode:NSLineBreakByTruncatingTail]; // un titre trop long finit par ...
    return [NSDictionary dictionaryWithObjectsAndKeys:
            bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size], NSFontAttributeName,
            rgb(color, 1), NSForegroundColorAttributeName,
            paragraph, NSParagraphStyleAttributeName, nil];
}

static NSString *timeText(int seconds)
{
    if (seconds < 0) seconds = 0;
    if (seconds >= 3600) return [NSString stringWithFormat:@"%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60];
    return [NSString stringWithFormat:@"%d:%02d", seconds / 60, seconds % 60];
}

// Faux si la fenêtre est fermée, réduite, ou entièrement cachée par d'autres
static BOOL windowShown(NSWindow *window)
{
    if (![window isVisible]) return NO;
#ifdef __APPLE__
    return ([window occlusionState] & NSWindowOcclusionStateVisible) != 0;
#else
    return YES;
#endif
}

// Géométrie (les vues sont retournées : y descend)
static const CGFloat kMargin = 14, kDisplayH = 112, kControlsY = 136, kListY = 192;
static const CGFloat kRowH = 32;

// ---------------------------------------------------------------------------
// Le fond de la fenêtre et le cadre de la liste
// ---------------------------------------------------------------------------
@interface kssPlayerBack : NSView
@end

@implementation kssPlayerBack

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    [rgb(kBack, 1) set];
    NSRectFill(b);
    fillRound(NSMakeRect(kMargin, kListY, b.size.width - kMargin * 2, b.size.height - kListY - kMargin), 8, rgb(kPanel, 1));
}

@end

// ---------------------------------------------------------------------------
// Une ligne de texte qui défile quand elle est trop longue. Sinon, elle ne bouge pas.
// ---------------------------------------------------------------------------
static const CGFloat kScrollSpeed = 30; // points par seconde
static const CGFloat kScrollGap   = 48; // blanc entre la fin du texte et sa reprise
static const double  kScrollWait  = 2;  // arrêt au début du texte, en secondes

@interface kssPlayerLine : NSView
{
    NSString *text;
    NSDictionary *style;
    CGFloat textWidth;
    NSTimeInterval began; // début du tour en cours
    NSTimer *timer;
}
- (id)initWithFrame:(NSRect)frame style:(NSDictionary *)aStyle;
- (void)showText:(NSString *)newText;
- (void)schedule;
@end

@implementation kssPlayerLine

- (id)initWithFrame:(NSRect)frame style:(NSDictionary *)aStyle
{
    self = [super initWithFrame:frame];
    if (self)
    {
        style = [aStyle retain];
        text = @"";
        [self setAutoresizingMask:NSViewWidthSizable];
    }
    return self;
}

- (void)dealloc
{
    [timer invalidate];
    [text release];
    [style release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }

- (BOOL)tooLong { return textWidth > [self bounds].size.width; }

- (void)showText:(NSString *)newText
{
    if ([newText isEqualToString:text]) return; // même texte : le défilement continue
    [text release];
    text = [newText copy];
    textWidth = ceil([text sizeWithAttributes:style].width);
    began = [NSDate timeIntervalSinceReferenceDate];
    [self setNeedsDisplay:YES];
    [self schedule];
}

// Le minuteur n'existe que si le texte dépasse, et ralentit quand la fenêtre est cachée
- (void)schedule
{
    [timer invalidate];
    timer = nil;
    if (![self tooLong]) return;
    
    NSTimeInterval wait = began + kScrollWait - [NSDate timeIntervalSinceReferenceDate];
    if (wait < 1.0 / 30) wait = 1.0 / 30;
    if (!windowShown([self window]) && wait < 0.5) wait = 0.5;
    timer = [NSTimer timerWithTimeInterval:wait target:self selector:@selector(tick:) userInfo:nil repeats:NO];
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
}

- (void)tick:(NSTimer *)aTimer
{
    timer = nil;
    if (windowShown([self window])) [self setNeedsDisplay:YES];
    [self schedule];
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    NSRectClip(b); // depuis macOS 14, une vue peut dessiner hors de son cadre
    [rgb(kDark, 1) set];
    NSRectFill(b);
    if (![self tooLong])
    {
        [text drawAtPoint:NSZeroPoint withAttributes:style];
        return;
    }
    
    if (timer == nil) // la fenêtre vient d'être rétrécie : le texte ne tient plus
    {
        began = [NSDate timeIntervalSinceReferenceDate];
        [self schedule];
    }
    
    // Deux exemplaires à la suite : le tour finit exactement comme il commence
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    CGFloat turn = textWidth + kScrollGap, x = 0;
    if (now > began + kScrollWait) x = (now - began - kScrollWait) * kScrollSpeed;
    if (x >= turn)
    {
        x = 0;
        began = now;
    }
    x = round(x * 2) / 2; // net sur un écran Retina
    [text drawAtPoint:NSMakePoint(-x, 0) withAttributes:style];
    [text drawAtPoint:NSMakePoint(turn - x, 0) withAttributes:style];
    
    // Les bords s'estompent
    CGFloat fade = 14;
    NSGradient *gradient = [[[NSGradient alloc] initWithStartingColor:rgb(kDark, 1) endingColor:rgb(kDark, 0)] autorelease];
    if (x > 0) [gradient drawInRect:NSMakeRect(0, 0, fade, b.size.height) angle:0];
    [gradient drawInRect:NSMakeRect(b.size.width - fade, 0, fade, b.size.height) angle:180];
}

@end

// ---------------------------------------------------------------------------
// L'afficheur : titre, fichier, temps et progression
// ---------------------------------------------------------------------------
@interface kssPlayerDisplay : NSView
{
    kssPlayerLine *title, *file;
    int  elapsed, duration;
    BOOL endless;   // la durée de la liste est ignorée
    BOOL remaining; // un clic sur le temps : temps restant au lieu du temps écoulé
}
- (void)showTitle:(NSString *)newTitle file:(NSString *)newFile;
- (void)showElapsed:(int)seconds of:(int)total endless:(BOOL)isEndless;
@end

@implementation kssPlayerDisplay

- (id)initWithFrame:(NSRect)frame
{
    self = [super initWithFrame:frame];
    if (self)
    {
        CGFloat width = frame.size.width - 14 - 118; // à droite : le temps
        title = [[[kssPlayerLine alloc] initWithFrame:NSMakeRect(14, 9, width, 22) style:textStyle(16, YES, kText)] autorelease];
        file = [[[kssPlayerLine alloc] initWithFrame:NSMakeRect(14, 32, width, 16) style:textStyle(11, NO, kSoft)] autorelease];
        [self addSubview:title];
        [self addSubview:file];
        [self showTitle:@"KSS X" file:@"Open a .kss, .k3u, .m3u or .zip file"];
    }
    return self;
}

- (BOOL)isFlipped { return YES; }

- (NSRect)timeRect { return NSMakeRect([self bounds].size.width - 104, 8, 92, 42); }

- (void)showTitle:(NSString *)newTitle file:(NSString *)newFile
{
    [title showText:newTitle];
    [file showText:newFile];
}

- (void)showElapsed:(int)seconds of:(int)total endless:(BOOL)isEndless
{
    if (seconds == elapsed && total == duration && isEndless == endless) return;
    elapsed = seconds;
    duration = total;
    endless = isEndless;
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event
{
    if (!NSPointInRect([self convertPoint:[event locationInWindow] fromView:nil], [self timeRect])) return;
    remaining = !remaining;
    [self setNeedsDisplay:YES];
}

- (void)drawRight:(NSString *)text y:(CGFloat)y style:(NSDictionary *)style
{
    [text drawAtPoint:NSMakePoint([self bounds].size.width - 14 - [text sizeWithAttributes:style].width, y) withAttributes:style];
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    fillRound(b, 8, rgb(kDark, 1));
    
    if (duration > 0)
    {
        BOOL left = remaining && !endless;
        NSString *now = left ? [@"-" stringByAppendingString:timeText(duration - elapsed)] : timeText(elapsed);
        [self drawRight:now y:6 style:textStyle(20, YES, kGreen)];
        [self drawRight:(endless ? @"no limit" : timeText(duration)) y:32 style:textStyle(11, NO, kSoft)];
    }
    
    // Progression
    NSRect track = NSMakeRect(14, b.size.height - 12, b.size.width - 28, 4);
    fillRound(track, 2, rgb(kButton, 1));
    if (duration > 0 && !endless && elapsed > 0)
    {
        track.size.width *= elapsed >= duration ? 1.0 : (CGFloat)elapsed / duration;
        if (track.size.width >= 4) fillRound(track, 2, rgb(kGreen, 1));
    }
}

@end

// ---------------------------------------------------------------------------
// L'onde du mélange complet. Une vue à part : seule à être redessinée en continu.
// ---------------------------------------------------------------------------
#define WAVE_POINTS 240

@interface kssPlayerWave : NSView
{
    signed char points[WAVE_POINTS];
}
- (void)update;
@end

@implementation kssPlayerWave

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }

- (void)update
{
    signed char fresh[WAVE_POINTS];
    if (![mixingDesk mixWave:fresh count:WAVE_POINTS]) return; // en pause : l'image se fige
    if (memcmp(points, fresh, sizeof(points)) == 0) return;
    memcpy(points, fresh, sizeof(points));
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    [rgb(kDark, 1) set];
    NSRectFill(b);
    
    CGFloat step = b.size.width / (WAVE_POINTS - 1), middle = b.size.height / 2, scale = (b.size.height - 3) / 2 / 127;
    NSBezierPath *line = [NSBezierPath bezierPath], *area = [NSBezierPath bezierPath];
    [area moveToPoint:NSMakePoint(0, middle)];
    for (int i = 0; i < WAVE_POINTS; i++)
    {
        NSPoint p = NSMakePoint(i * step, middle - points[i] * scale);
        if (i == 0) [line moveToPoint:p]; else [line lineToPoint:p];
        [area lineToPoint:p];
    }
    [area lineToPoint:NSMakePoint(b.size.width, middle)];
    [area closePath];
    [rgb(kGreen, 0.2) set];
    [area fill];
    [rgb(kGreen, 1) set];
    [line setLineWidth:1.2];
    [line stroke];
}

@end

// ---------------------------------------------------------------------------
// Les boutons
// ---------------------------------------------------------------------------
typedef enum { FaceText = 0, FacePlay, FacePause, FacePrevious, FaceNext } ButtonFace;

// Une simple vue qui gère elle-même la souris, comme les boutons de la table de mixage
@interface kssPlayerButton : NSView
{
    ButtonFace face;
    BOOL lit;
    BOOL down;      // enfoncé, souris dessus
    NSString *title;
    id  target;     // non retenu : c'est le lecteur, qui contient le bouton
    SEL action;
}
- (id)initWithFrame:(NSRect)frame face:(ButtonFace)aFace title:(NSString *)aTitle target:(id)aTarget action:(SEL)anAction;
- (void)setFace:(ButtonFace)aFace;
- (void)setLit:(BOOL)isLit;
- (BOOL)isLit;
@end

@implementation kssPlayerButton

- (id)initWithFrame:(NSRect)frame face:(ButtonFace)aFace title:(NSString *)aTitle target:(id)aTarget action:(SEL)anAction
{
    self = [super initWithFrame:frame];
    if (self)
    {
        face = aFace;
        title = [aTitle copy];
        target = aTarget;
        action = anAction;
        [self setToolTip:title];
#ifdef __APPLE__
        [self setAccessibilityElement:YES]; // pour VoiceOver
        [self setAccessibilityRole:NSAccessibilityButtonRole];
        [self setAccessibilityLabel:title];
#endif
    }
    return self;
}

- (void)dealloc
{
    [title release];
    [super dealloc];
}

- (NSString *)title { return title; }

- (void)press
{
    [NSApp sendAction:action to:target from:self];
}

#ifdef __APPLE__
- (BOOL)accessibilityPerformPress
{
    [self press];
    return YES;
}
#endif

- (void)setDown:(BOOL)isDown
{
    if (isDown == down) return;
    down = isDown;
    [self setNeedsDisplay:YES];
}

- (BOOL)isUnderMouse:(NSEvent *)event
{
    return NSPointInRect([self convertPoint:[event locationInWindow] fromView:nil], [self bounds]);
}

- (void)mouseDown:(NSEvent *)event { [self setDown:YES]; }

- (void)mouseDragged:(NSEvent *)event { [self setDown:[self isUnderMouse:event]]; }

// Relâché ailleurs : on a changé d'avis, rien ne se passe
- (void)mouseUp:(NSEvent *)event
{
    [self setDown:NO];
    if ([self isUnderMouse:event]) [self press];
}

- (BOOL)isFlipped { return YES; }

- (void)setFace:(ButtonFace)aFace
{
    if (aFace == face) return;
    face = aFace;
    [self setNeedsDisplay:YES];
}

// Un seul clic suffit, même si une autre fenêtre (la table, par exemple) est au premier plan
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

// Allumé en jaune
- (void)setLit:(BOOL)isLit
{
    if (isLit == lit) return;
    lit = isLit;
    [self setNeedsDisplay:YES];
}

- (BOOL)isLit { return lit; }

static void triangle(CGFloat x, CGFloat y, CGFloat w, CGFloat h) // w négatif : vers la gauche
{
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p moveToPoint:NSMakePoint(x, y - h / 2)];
    [p lineToPoint:NSMakePoint(x + w, y)];
    [p lineToPoint:NSMakePoint(x, y + h / 2)];
    [p closePath];
    [p fill];
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    CGFloat x = NSMidX(b), y = NSMidY(b);
    
    if (face == FaceText)
    {
        fillRound(b, 5, rgb(kDark, 1));
        fillRound(NSInsetRect(b, 1, 1), 4, rgb(lit ? kAmber : kButton, down ? 0.6 : 1));
        NSDictionary *style = textStyle(10, YES, lit ? 0x101214 : kSoft);
        NSSize size = [title sizeWithAttributes:style];
        [title drawAtPoint:NSMakePoint(round(x - size.width / 2), round(y - size.height / 2)) withAttributes:style];
        return;
    }
    
    BOOL main = face == FacePlay || face == FacePause;
    [rgb(main ? kGreen : kButton, down ? 0.6 : 1) set];
    [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(b, 1, 1)] fill];
    [rgb(main ? 0x101214 : kText, 1) set];
    switch (face)
    {
        case FacePlay:
            triangle(x - 6, y, 15, 18);
            break;
        case FacePause:
            NSRectFill(NSMakeRect(x - 7, y - 8, 5, 16));
            NSRectFill(NSMakeRect(x + 2, y - 8, 5, 16));
            break;
        case FacePrevious:
            NSRectFill(NSMakeRect(x - 7, y - 6, 2, 12));
            triangle(x + 6, y, -10, 12);
            break;
        default:
            NSRectFill(NSMakeRect(x + 5, y - 6, 2, 12));
            triangle(x - 6, y, 10, 12);
    }
}

@end

// ---------------------------------------------------------------------------
// La liste : une vraie NSTableView (flèches, défilement, VoiceOver), dont on dessine les lignes
// ---------------------------------------------------------------------------
@interface kssPlayerTable : NSTableView
{
    NSArray  *tracks;    // non retenu : appartient au lecteur
    NSInteger playing;
    BOOL      stopped;   // en pause
}
- (void)showTracks:(NSArray *)newTracks;
- (void)showPlaying:(NSInteger)row paused:(BOOL)isPaused;
@end

@implementation kssPlayerTable

- (void)showTracks:(NSArray *)newTracks
{
    tracks = newTracks;
    playing = -1;
    [self reloadData];
}

- (void)redrawRow:(NSInteger)row
{
    if (row >= 0 && row < [self numberOfRows]) [self setNeedsDisplayInRect:[self rectOfRow:row]];
}

- (void)showPlaying:(NSInteger)row paused:(BOOL)isPaused
{
    [self redrawRow:playing];
    playing = row;
    stopped = isPaused;
    [self redrawRow:playing];
}

- (void)highlightSelectionInClipRect:(NSRect)clip { } // dessinée dans drawRow:clipRect:

- (void)drawRow:(NSInteger)row clipRect:(NSRect)clip
{
    if (row < 0 || row >= (NSInteger)[tracks count]) return;
    NSDictionary *track = [tracks objectAtIndex:row];
    NSRect r = [self rectOfRow:row];
    BOOL now = row == playing, selected = [self isRowSelected:row];
    CGFloat right = MIN(NSMaxX(r), NSMaxX([self visibleRect])) - 14, middle = NSMidY(r);
    
    if (now)           fillRound(NSInsetRect(r, 3, 1), 5, rgb(kGreen, 0.16));
    if (selected)      fillRound(NSInsetRect(r, 3, 1), 5, rgb(0xffffff, 0.10));
    else if (row & 1)  fillRound(NSInsetRect(r, 3, 1), 5, rgb(0xffffff, 0.025));
    
    // Numéro, ou symbole du morceau en cours
    if (now)
    {
        [rgb(kGreen, 1) set];
        if (stopped)
        {
            NSRectFill(NSMakeRect(28, middle - 5, 3, 10));
            NSRectFill(NSMakeRect(34, middle - 5, 3, 10));
        }
        else triangle(28, middle, 10, 11);
    }
    else
    {
        NSString *number = [NSString stringWithFormat:@"%@", [track objectForKey:@"trackNumber"]];
        NSDictionary *style = textStyle(11, NO, 0x8d95a0);
        NSSize size = [number sizeWithAttributes:style];
        [number drawAtPoint:NSMakePoint(38 - size.width, round(middle - size.height / 2)) withAttributes:style];
    }
    
    NSString *length = timeText([[track objectForKey:@"trackDuration"] intValue]);
    NSDictionary *style = textStyle(11, NO, now ? kGreen : kSoft);
    NSSize size = [length sizeWithAttributes:style];
    [length drawAtPoint:NSMakePoint(right - size.width, round(middle - size.height / 2)) withAttributes:style];
    
    NSString *name = [track objectForKey:@"trackTitle"];
    if ([name length] == 0) name = @"Untitled";
    style = textStyle(13, now, now ? kGreen : kText);
    CGFloat height = ceil([name sizeWithAttributes:style].height);
    [name drawInRect:NSMakeRect(54, round(middle - height / 2), right - 54 - 56, height) withAttributes:style];
}

// Entrée joue la ligne choisie
- (void)keyDown:(NSEvent *)event
{
    NSString *keys = [event charactersIgnoringModifiers];
    unichar key = [keys length] ? [keys characterAtIndex:0] : 0;
    if (key == NSCarriageReturnCharacter || key == NSEnterCharacter)
        [NSApp sendAction:[self doubleAction] to:[self target] from:self];
    else
        [super keyDown:event];
}

@end

// ---------------------------------------------------------------------------
@interface kssPlayer ()
- (BOOL)openPath:(NSString *)filePath;
- (void)buildWindow;
- (void)playItem:(NSInteger)item;
- (void)showState;
- (void)setupEventMonitor;
- (void)setupRemoteCommands;
- (void)updateNowPlaying;
- (void)scheduleWave;
@end

@implementation kssPlayer

@synthesize eventMonitor;

#pragma mark Fenêtre

- (instancetype)initWithWindowNibName:(NSString *)nibName coordinator:(id)coordinator
{
    NSWindow *window = [[[NSWindow alloc] initWithContentRect:NSMakeRect(200, 200, 500, 640)
                                                    styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                              NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
                                                      backing:NSBackingStoreBuffered
                                                        defer:YES] autorelease];
    self = [super initWithWindow:window];
    if (self)
    {
        self.coordinator = coordinator;
        [self setShouldCascadeWindows:NO]; // la fenêtre revient là où on l'a laissée
        selectedPlayListItem = -1;
        paused = true;
        [self buildWindow];
        [self setupEventMonitor];
        [self setupRemoteCommands];
    }
    return self;
}

- (kssPlayerButton *)addButton:(NSRect)rect face:(ButtonFace)face title:(NSString *)title action:(SEL)action right:(BOOL)right
{
    kssPlayerButton *button = [[[kssPlayerButton alloc] initWithFrame:rect face:face title:title target:self action:action] autorelease];
    if (right) [button setAutoresizingMask:NSViewMinXMargin];
    [[[self window] contentView] addSubview:button];
    return button;
}

- (void)buildWindow
{
    NSWindow *window = [self window];
    NSRect all = [[window contentView] frame];
    all.origin = NSZeroPoint;
    CGFloat w = all.size.width;
    
    kssPlayerBack *back = [[[kssPlayerBack alloc] initWithFrame:all] autorelease];
    [window setContentView:back];
    [window setTitle:@"KSS X"];
    [window setReleasedWhenClosed:NO];
    [window setMinSize:NSMakeSize(470, 340)];
    [window setBackgroundColor:rgb(kBack, 1)];
#ifdef __APPLE__
    [window setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]];
    [window setTitlebarAppearsTransparent:YES];
    [back setWantsLayer:YES];
#endif
    
    display = [[[kssPlayerDisplay alloc] initWithFrame:NSMakeRect(kMargin, 10, w - kMargin * 2, kDisplayH)] autorelease];
    [display setAutoresizingMask:NSViewWidthSizable];
    [back addSubview:display];
    
    wave = [[[kssPlayerWave alloc] initWithFrame:NSMakeRect(14, 52, w - kMargin * 2 - 28, 44)] autorelease];
    [wave setAutoresizingMask:NSViewWidthSizable];
    [display addSubview:wave];
    
    [self addButton:NSMakeRect(kMargin, kControlsY + 4, 36, 36) face:FacePrevious title:@"Previous" action:@selector(previous:) right:NO];
    playButton = [self addButton:NSMakeRect(kMargin + 44, kControlsY, 44, 44) face:FacePlay title:@"Play / Pause" action:@selector(togglePause:) right:NO];
    [self addButton:NSMakeRect(kMargin + 96, kControlsY + 4, 36, 36) face:FaceNext title:@"Next" action:@selector(next:) right:NO];
    
    CGFloat y = kControlsY + 10, x = w - kMargin;
    [self addButton:NSMakeRect(x -= 52, y, 52, 24) face:FaceText title:@"OPEN" action:@selector(openFromButton:) right:YES];
    mixerButton = [self addButton:NSMakeRect(x -= 64, y, 58, 24) face:FaceText title:@"MIXER" action:@selector(showMixingDesk:) right:YES];
    kssPlayerButton *toggle = [self addButton:NSMakeRect(x -= 96, y, 90, 24) face:FaceText title:@"IGNORE TIME" action:@selector(respectTime:) right:YES];
    [toggle setToolTip:@"Ignore the playlist time: the song plays until you change it"];
    [self addButton:NSMakeRect(x -= 90, y, 84, 24) face:FaceText title:@"RANDOMIZE" action:@selector(randomize:) right:YES];
    
    NSRect list = NSMakeRect(kMargin + 2, kListY + 6, w - kMargin * 2 - 4, all.size.height - kListY - kMargin - 12);
    NSScrollView *scroll = [[[NSScrollView alloc] initWithFrame:list] autorelease];
    [scroll setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [scroll setHasVerticalScroller:YES];
    [scroll setHasHorizontalScroller:NO];
    [scroll setAutohidesScrollers:YES];
    [scroll setBorderType:NSNoBorder];
    [scroll setDrawsBackground:YES];
    [scroll setBackgroundColor:rgb(kPanel, 1)];
    
    list.origin = NSZeroPoint;
    table = [[[kssPlayerTable alloc] initWithFrame:list] autorelease];
    NSTableColumn *column = [[[NSTableColumn alloc] initWithIdentifier:@"track"] autorelease];
    [column setEditable:NO];
    [column setWidth:list.size.width];
    [column setResizingMask:NSTableColumnAutoresizingMask];
    [table addTableColumn:column];
    [table setHeaderView:nil];
    [table setGridStyleMask:NSTableViewGridNone];
    [table setIntercellSpacing:NSMakeSize(0, 0)];
    [table setRowHeight:kRowH];
    [table setBackgroundColor:rgb(kPanel, 1)];
    [table setColumnAutoresizingStyle:NSTableViewUniformColumnAutoresizingStyle];
    [table setAllowsMultipleSelection:NO];
    [table setFocusRingType:NSFocusRingTypeNone];
#ifdef __APPLE__
    [table setStyle:NSTableViewStylePlain];
#endif
    [table setDataSource:(id)self];
    [table setTarget:self];
    [table setDoubleAction:@selector(onDoubleClick:)];
    [scroll setDocumentView:table];
    [table sizeLastColumnToFit];
    [back addSubview:scroll];
    
    [window setInitialFirstResponder:table];
    [window center];
    [window setFrameAutosaveName:@"kssPlayerWindow"];
    
    // MIXER est allumé tant que la table est ouverte, quelle que soit la façon de l'ouvrir ou de la fermer
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(windowsChanged:) name:@"mixingDeskOpened" object:nil];
    [center addObserver:self selector:@selector(windowsChanged:) name:NSWindowWillCloseNotification object:nil];
}

- (void)windowsChanged:(NSNotification *)notification
{
    // Au tour suivant : au moment de WillClose, la fenêtre est encore visible
    [self performSelector:@selector(showMixerState) withObject:nil afterDelay:0];
}

- (void)showMixerState
{
    [mixerButton setLit:[mixingDesk deskIsOpen]];
}

- (void)dealloc
{
    [waveTimer invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    if (@available(macOS 10.12.2, *))
    {
        MPRemoteCommandCenter *center = [MPRemoteCommandCenter sharedCommandCenter];
        [center.playCommand            removeTarget:self];
        [center.pauseCommand           removeTarget:self];
        [center.togglePlayPauseCommand removeTarget:self];
        [center.nextTrackCommand       removeTarget:self];
        [center.previousTrackCommand   removeTarget:self];
    }
    if (self.eventMonitor)
    {
        [NSEvent removeMonitor:self.eventMonitor];
        self.eventMonitor = nil;
    }
    [table setDataSource:nil];
    [table showTracks:nil];
    [m3uArray release];
    [super dealloc];
}

- (void)showWindow:(id)sender
{
    [super showWindow:sender];
    [self scheduleWave];
}

// Barre d'espace : pause. Sauf dans un champ de texte, où elle doit écrire une espace.
- (void)setupEventMonitor
{
    if (self.eventMonitor) [NSEvent removeMonitor:self.eventMonitor];
    
    self.eventMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown
                                          handler:^NSEvent * _Nullable(NSEvent *event) {
        if ([[event characters] isEqualToString:@" "] && ![[[event window] firstResponder] isKindOfClass:[NSText class]])
        {
            if (![event isARepeat]) [self togglePause:nil];
            return nil;
        }
        return event;
    }];
}

#pragma mark Affichage

// L'onde : 30 images par seconde pendant la lecture, 2 si la fenêtre est cachée, arrêtée en pause
- (void)scheduleWave
{
    [waveTimer invalidate];
    waveTimer = nil;
    if (paused || selectedPlayListItem < 0) return;
    
    waveTimer = [NSTimer timerWithTimeInterval:(windowShown([self window]) ? 1.0 / 30 : 0.5) target:self selector:@selector(waveTick:) userInfo:nil repeats:NO];
    [[NSRunLoop mainRunLoop] addTimer:waveTimer forMode:NSRunLoopCommonModes];
}

- (void)waveTick:(NSTimer *)timer
{
    waveTimer = nil;
    if (windowShown([self window])) [wave update];
    [self scheduleWave];
}

- (void)showTime
{
    [display showElapsed:secondPlayed of:trackDuration endless:m_respectTime];
}

- (void)showState
{
    [playButton setFace:paused ? FacePlay : FacePause];
    [table showPlaying:selectedPlayListItem paused:paused];
    [self showTime];
    [self updateNowPlaying];
    [self scheduleWave];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView
{
    return [m3uArray count];
}

// Le texte lu par VoiceOver ; à l'écran, c'est kssPlayerTable qui dessine
- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
    if (row < 0 || row >= (NSInteger)[m3uArray count]) return @"";
    NSDictionary *track = [m3uArray objectAtIndex:row];
    return [NSString stringWithFormat:@"%@, %@", [track objectForKey:@"trackTitle"], timeText([[track objectForKey:@"trackDuration"] intValue])];
}

#pragma mark Lecture

- (int)aleatoire:(int)max
{
    return arc4random_uniform(max + 1); // de 0 à max inclus
}

// Joue une entrée de la liste depuis le début
- (void)playItem:(NSInteger)item
{
    if (item < 0 || item >= (NSInteger)[m3uArray count]) return;
    
    NSDictionary *track = [m3uArray objectAtIndex:item];
    NSString *file = [track objectForKey:@"fileLocation"], *title = [track objectForKey:@"trackTitle"];
    id number = [track objectForKey:@"trackNumber"];
    
    selectedPlayListItem = item;
    secondPlayed = 0;
    trackDuration = [[track objectForKey:@"trackDuration"] intValue];
    if (trackDuration <= 0) trackDuration = (int)[_coordinator defaultPlayTime];
    
    [_coordinator setfile:file];
    [_coordinator setTrack:[number intValue]]; // relance aussi la lecture après une pause
    paused = false;
    
    [table selectRowIndexes:[NSIndexSet indexSetWithIndex:item] byExtendingSelection:NO];
    [table scrollRowToVisible:item];
    [display showTitle:([title length] ? title : @"Untitled")
                  file:[NSString stringWithFormat:@"%@  -  track %@", [file lastPathComponent], number]];
    [self showState];
}

- (IBAction)onDoubleClick:(id)sender
{
    // Un double-clic sous le dernier morceau ne désigne rien
    if ([[NSApp currentEvent] type] == NSEventTypeLeftMouseUp && [table clickedRow] < 0) return;
    [self playItem:[table selectedRow]];
}

- (IBAction)next:(id)sender
{
    NSInteger count = [m3uArray count];
    if (count == 0) return;
    
    NSInteger item;
    if (m_randomize && count > 1)
    {
        // Au hasard, mais jamais deux fois de suite le même
        item = [self aleatoire:(int)count - 2];
        if (item >= selectedPlayListItem) item++;
    }
    else item = (selectedPlayListItem + 1) % count;
    [self playItem:item];
}

// Dans les trois premières secondes : le morceau d'avant. Ensuite : retour au début.
- (IBAction)previous:(id)sender
{
    NSInteger count = [m3uArray count], item = selectedPlayListItem;
    if (count == 0) return;
    if (secondPlayed <= 3) item = item > 0 ? item - 1 : count - 1;
    [self playItem:item];
}

- (IBAction)togglePause:(id)sender
{
    if ([m3uArray count] == 0) // rien à jouer : autant choisir un fichier
    {
        if (sender == playButton) [self openFile];
        return;
    }
    paused = !paused;
    [_coordinator togglePause];
    [self showState];
}

- (IBAction)randomize:(id)sender
{
    m_randomize = !m_randomize;
    if ([sender isKindOfClass:[kssPlayerButton class]]) [sender setLit:m_randomize];
}

- (IBAction)respectTime:(id)sender
{
    m_respectTime = !m_respectTime;
    if ([sender isKindOfClass:[kssPlayerButton class]]) [sender setLit:m_respectTime];
    [self showTime];
}

- (void)timeUpdated
{
    secondPlayed++;
    if (secondPlayed >= trackDuration && !m_respectTime) [self next:nil];
    else [self showTime];
}

- (void)resetTime
{
    secondPlayed = 0;
    [self showTime];
}

- (void)showMixingDesk:(id)sender
{
    // Au tour suivant : ouvrir la table change la fenêtre active, le clic doit être fini avant
    [self performSelector:@selector(toggleMixingDesk) withObject:nil afterDelay:0];
}

- (void)toggleMixingDesk
{
    [mixingDesk toggleDesk];
    [self showMixerState];
}

#pragma mark Ouverture

- (void)openRecent:(NSString *)filename
{
    [self openPath:filename];
}

- (void)openFromButton:(id)sender
{
    [self openFile];
}

- (IBAction)openFile
{
    // Suspendre temporairement le moniteur : la barre d'espace appartient au panneau
    if (self.eventMonitor)
    {
        [NSEvent removeMonitor:self.eventMonitor];
        self.eventMonitor = nil;
    }
    
    NSOpenPanel *op = [NSOpenPanel openPanel];
    [op setAllowedFileTypes:[NSArray arrayWithObjects:@"m3u", @"k3u", @"kss", @"mpk", @"opx", @"mgs", @"mbm", @"bgm", @"bgr", @"zip", nil]];
    
    if ([op runModal] == NSModalResponseOK)
    {
        NSString *filePath = [[op URL] path];
        
        // Dans les fichiers récents : le zip lui-même, pas son contenu
        if ([self openPath:filePath])
            [[NSDocumentController sharedDocumentController] noteNewRecentDocumentURL:[NSURL fileURLWithPath:filePath]];
    }
    [[self window] makeKeyAndOrderFront:nil];
    [self setupEventMonitor];
    [self scheduleWave];
}

// Ouverture commune au panneau, au Finder et aux fichiers récents.
// Accepte une musique, une liste, ou un zip : sa .k3u, sinon sa .m3u, sinon son .kss.
// Renvoie NO s'il n'y a rien à jouer ; la liste en cours est alors conservée.
- (BOOL)openPath:(NSString *)filePath
{
    NSString *musicPath = filePath; // ce qu'on ouvre vraiment
    BOOL isZip = [KSSArchive isArchive:filePath];
    
    if (isZip) musicPath = [KSSArchive fileToOpenInArchive:filePath];
    if (musicPath == nil)
    {
        NSLog(@"KSS-X : aucune musique dans %@", filePath);
        NSBeep();
        return NO;
    }
    NSLog(@"KSS-X ouvre : %@", musicPath);
    
    NSString *extension = [[musicPath pathExtension] lowercaseString];
    NSMutableArray *newList;
    
    if ([extension isEqualToString:@"m3u"] || [extension isEqualToString:@"k3u"])
    {
        m3uParser *parser = [[m3uParser alloc] init];
        newList = [parser parseM3uFile:musicPath];
        [parser release];
        
        // Liste vide ou illisible : dans un zip, on se rabat sur la musique
        if ([newList count] == 0 && isZip)
        {
            NSArray *music = [KSSArchive filesInArchive:filePath withExtensions:
                              [NSArray arrayWithObjects:@"kss", @"mgs", @"bgm", @"mbm", @"mpk", @"opx", nil]];
            if ([music count]) newList = [self openKss:[music objectAtIndex:0]];
        }
    }
    else newList = [self openKss:musicPath];
    
    if ([newList count] == 0)
    {
        NSBeep();
        return NO;
    }
    
    [newList retain];
    selectedPlayListItem = -1;
    NSMutableArray *oldList = m3uArray;
    m3uArray = newList;
    [table showTracks:m3uArray];
    [oldList release];
    
    [self playItem:0];
    return YES;
}

// Une musique sans liste : ses 256 morceaux possibles
- (NSMutableArray *)openKss:(NSString *)fileLocation
{
    NSMutableArray *list = [NSMutableArray arrayWithCapacity:256];
    for (int i = 0; i <= 255; i++)
    {
        [list addObject:[NSMutableDictionary dictionaryWithObjectsAndKeys:
                         @"1", @"fileActivated",
                         fileLocation, @"fileLocation",
                         @"KSS", @"fileType",
                         [NSNumber numberWithInt:i], @"trackNumber",
                         @"No title specified", @"trackTitle",
                         [NSNumber numberWithInt:(int)[_coordinator defaultPlayTime]], @"trackDuration",
                         @"0", @"trackLoopTime",
                         @"0", @"trackFadeOut", nil]];
    }
    return list;
}

#pragma mark Touches multimédia

// Clavier, écouteurs, centre de contrôle (macOS 10.12.2 et plus)
- (void)setupRemoteCommands
{
    if (@available(macOS 10.12.2, *))
    {
        MPRemoteCommandCenter *center = [MPRemoteCommandCenter sharedCommandCenter];
        [center.playCommand            addTarget:self action:@selector(remotePlay:)];
        [center.pauseCommand           addTarget:self action:@selector(remotePause:)];
        [center.togglePlayPauseCommand addTarget:self action:@selector(remoteToggle:)];
        [center.nextTrackCommand       addTarget:self action:@selector(remoteNext:)];
        [center.previousTrackCommand   addTarget:self action:@selector(remotePrevious:)];
    }
}

- (MPRemoteCommandHandlerStatus)remotePlay:(MPRemoteCommandEvent *)event API_AVAILABLE(macos(10.12.2))
{
    if ([m3uArray count] == 0) return MPRemoteCommandHandlerStatusNoSuchContent;
    dispatch_async(dispatch_get_main_queue(), ^{ if (paused) [self togglePause:nil]; });
    return MPRemoteCommandHandlerStatusSuccess;
}

- (MPRemoteCommandHandlerStatus)remotePause:(MPRemoteCommandEvent *)event API_AVAILABLE(macos(10.12.2))
{
    if ([m3uArray count] == 0) return MPRemoteCommandHandlerStatusNoSuchContent;
    dispatch_async(dispatch_get_main_queue(), ^{ if (!paused) [self togglePause:nil]; });
    return MPRemoteCommandHandlerStatusSuccess;
}

- (MPRemoteCommandHandlerStatus)remoteToggle:(MPRemoteCommandEvent *)event API_AVAILABLE(macos(10.12.2))
{
    if ([m3uArray count] == 0) return MPRemoteCommandHandlerStatusNoSuchContent;
    dispatch_async(dispatch_get_main_queue(), ^{ [self togglePause:nil]; });
    return MPRemoteCommandHandlerStatusSuccess;
}

- (MPRemoteCommandHandlerStatus)remoteNext:(MPRemoteCommandEvent *)event API_AVAILABLE(macos(10.12.2))
{
    if ([m3uArray count] == 0) return MPRemoteCommandHandlerStatusNoSuchContent;
    dispatch_async(dispatch_get_main_queue(), ^{ [self next:nil]; });
    return MPRemoteCommandHandlerStatusSuccess;
}

- (MPRemoteCommandHandlerStatus)remotePrevious:(MPRemoteCommandEvent *)event API_AVAILABLE(macos(10.12.2))
{
    if ([m3uArray count] == 0) return MPRemoteCommandHandlerStatusNoSuchContent;
    dispatch_async(dispatch_get_main_queue(), ^{ [self previous:nil]; });
    return MPRemoteCommandHandlerStatusSuccess;
}

// Dit à macOS ce qui joue : sans cela, les touches peuvent partir vers une autre application
- (void)updateNowPlaying
{
    if (selectedPlayListItem < 0 || selectedPlayListItem >= (NSInteger)[m3uArray count]) return;
    if (@available(macOS 10.12.2, *))
    {
        NSDictionary *track = [m3uArray objectAtIndex:selectedPlayListItem];
        NSString *title = [track objectForKey:@"trackTitle"];
        NSString *file = [[track objectForKey:@"fileLocation"] lastPathComponent];
        
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        [info setObject:(title ? title : @"KSS-X") forKey:MPMediaItemPropertyTitle];
        if (file) [info setObject:file forKey:MPMediaItemPropertyAlbumTitle];
        [info setObject:[NSNumber numberWithDouble:trackDuration] forKey:MPMediaItemPropertyPlaybackDuration];
        [info setObject:[NSNumber numberWithDouble:secondPlayed] forKey:MPNowPlayingInfoPropertyElapsedPlaybackTime];
        [info setObject:[NSNumber numberWithDouble:(paused ? 0.0 : 1.0)] forKey:MPNowPlayingInfoPropertyPlaybackRate];
        
        MPNowPlayingInfoCenter *center = [MPNowPlayingInfoCenter defaultCenter];
        center.nowPlayingInfo = info;
        center.playbackState = paused ? MPNowPlayingPlaybackStatePaused : MPNowPlayingPlaybackStatePlaying;
    }
}

@end
