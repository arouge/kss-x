#import "kssPlayer.h"
#import "KSSArchive.h"
#import "mixingDesk.h"
#import "waveDrag.h"
#import "trackerWindow.h"
#import "soundSpectrum.h"
#import "darkAlert.h"
#import "localized.h"
#import <MediaPlayer/MediaPlayer.h>
#import <objc/runtime.h>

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
static const CGFloat kMargin = 14, kDisplayH = 112, kControlsY = 136, kListY = 192, kSearchH = 34;
static const CGFloat kRowH = 32;

// ---------------------------------------------------------------------------
// Le fond de la fenêtre et le cadre de la liste
// ---------------------------------------------------------------------------
// Tout ce que le lecteur sait ouvrir
static NSArray *musicExtensions(void)
{
    return [NSArray arrayWithObjects:@"k3u", @"m3u", @"kss", @"mpk", @"opx", @"mgs", @"mbm", @"bgm", @"bgr", @"vgm", @"vgz", @"zip", nil];
}

// Toute la fenêtre accepte les fichiers du Finder : ce que ses vues ne prennent pas arrive ici
@interface kssPlayerBack : NSView
{
    BOOL aimed; // un fichier est au-dessus
}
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
    if (aimed)
    {
        NSBezierPath *frame = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 5, 5) xRadius:9 yRadius:9];
        [frame setLineWidth:3];
        [rgb(kGreen, 1) set];
        [frame stroke];
    }
}

#pragma mark Fichiers lâchés sur la fenêtre

- (NSArray *)filesOf:(id<NSDraggingInfo>)info
{
    NSMutableArray *files = [NSMutableArray array];
    if ([info draggingSource]) return files; // un morceau de la liste, pas un fichier
    NSArray *urls = [[info draggingPasteboard] readObjectsForClasses:[NSArray arrayWithObject:[NSURL class]]
                                                             options:[NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES]
                                                                                                 forKey:NSPasteboardURLReadingFileURLsOnlyKey]];
    for (NSURL *url in urls)
        if ([musicExtensions() containsObject:[[url pathExtension] lowercaseString]]) [files addObject:[url path]];
    return files;
}

- (void)aim:(BOOL)on
{
    if (aimed == on) return;
    aimed = on;
    [self setNeedsDisplay:YES];
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info
{
    [self aim:[[self filesOf:info] count] > 0];
    return aimed ? NSDragOperationCopy : NSDragOperationNone;
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info { return aimed ? NSDragOperationCopy : NSDragOperationNone; }
- (void)draggingExited:(id<NSDraggingInfo>)info { [self aim:NO]; }

- (BOOL)performDragOperation:(id<NSDraggingInfo>)info
{
    NSArray *files = [self filesOf:info];
    [self aim:NO];
    if ([files count] == 0) return NO;
    // Au tour suivant : le Finder n'a pas à attendre la lecture du fichier
    [[[self window] windowController] performSelector:@selector(openFiles:) withObject:files afterDelay:0];
    return YES;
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
    int  aim;       // la seconde visée avec la souris, -1 : aucune. Elle reste affichée jusqu'à ce que le morceau y soit
    BOOL held, over; // la barre est tenue ; la souris est sur l'afficheur
    id   target;    // non retenu : c'est le lecteur
}
- (void)setTarget:(id)aTarget; // reçoit seekTo:, en secondes
- (void)landed;                // le morceau a rejoint la seconde visée
- (void)showTitle:(NSString *)newTitle file:(NSString *)newFile;
- (void)showElapsed:(int)seconds of:(int)total endless:(BOOL)isEndless;
@end

@implementation kssPlayerDisplay

- (id)initWithFrame:(NSRect)frame
{
    self = [super initWithFrame:frame];
    if (self)
    {
        aim = -1;
        CGFloat width = frame.size.width - 14 - 118; // à droite : le temps
        title = [[[kssPlayerLine alloc] initWithFrame:NSMakeRect(14, 9, width, 22) style:textStyle(16, YES, kText)] autorelease];
        file = [[[kssPlayerLine alloc] initWithFrame:NSMakeRect(14, 32, width, 16) style:textStyle(11, NO, kSoft)] autorelease];
        [self addSubview:title];
        [self addSubview:file];
        [self showTitle:@"KSS X" file:L(@"Open a .kss, .k3u, .m3u or .zip file")];
#ifdef __APPLE__
        [self addTrackingArea:[[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow |
                                NSTrackingInVisibleRect owner:self userInfo:nil] autorelease]];
#endif
    }
    return self;
}

- (void)setTarget:(id)aTarget { target = aTarget; }
- (void)mouseEntered:(NSEvent *)event { over = YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)event { over = NO; [self setNeedsDisplay:YES]; }

- (void)landed
{
    if (!held) aim = -1;
    [self setNeedsDisplay:YES];
}

- (BOOL)isFlipped { return YES; }

- (NSRect)timeRect { return NSMakeRect([self bounds].size.width - 104, 8, 92, 42); }

// La barre, et autour d'elle de quoi l'attraper sans viser
- (NSRect)barRect { return NSMakeRect(14, [self bounds].size.height - 12, [self bounds].size.width - 28, 4); }
- (NSRect)grabRect { return NSInsetRect([self barRect], -8, -6); }

- (void)showTitle:(NSString *)newTitle file:(NSString *)newFile
{
    held = NO; // un autre morceau
    aim = -1;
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

- (void)aimAt:(NSPoint)where
{
    NSRect bar = [self barRect];
    CGFloat part = (where.x - NSMinX(bar)) / bar.size.width;
    int wanted = (int)(MAX(0, MIN(1, part)) * duration);
    aim = MAX(0, MIN(wanted, duration - 1)); // la toute fin passerait au morceau suivant
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event
{
    NSPoint where = [self convertPoint:[event locationInWindow] fromView:nil];
    if (duration > 0 && NSPointInRect(where, [self grabRect]))
    {
        held = YES;
        [self aimAt:where];
        return;
    }
    if (!NSPointInRect(where, [self timeRect])) return;
    remaining = !remaining;
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)event
{
    if (held) [self aimAt:[self convertPoint:[event locationInWindow] fromView:nil]];
}

// Le morceau ne bouge qu'une fois la souris lâchée
- (void)mouseUp:(NSEvent *)event
{
    if (!held) return;
    held = NO;
    [target seekTo:aim];
}

- (void)drawRight:(NSString *)text y:(CGFloat)y style:(NSDictionary *)style
{
    [text drawAtPoint:NSMakePoint([self bounds].size.width - 14 - [text sizeWithAttributes:style].width, y) withAttributes:style];
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    int shown = aim >= 0 ? aim : elapsed;
    fillRound(b, 8, rgb(kDark, 1));
    
    if (duration > 0)
    {
        BOOL left = remaining && !endless;
        NSString *now = left ? [@"-" stringByAppendingString:timeText(duration - shown)] : timeText(shown);
        [self drawRight:now y:6 style:textStyle(20, YES, kGreen)];
        [self drawRight:(endless ? L(@"no limit") : timeText(duration)) y:32 style:textStyle(11, NO, kSoft)];
    }
    
    // Progression
    NSRect track = [self barRect];
    fillRound(track, 2, rgb(kButton, 1));
    if (duration <= 0) return; // avec IGNORE TIME, elle reste pleine une fois la durée dépassée
    track.size.width *= shown >= duration ? 1.0 : (CGFloat)shown / duration;
    if (track.size.width >= 4) fillRound(track, 2, rgb(kGreen, 1));
    if (over || held) fillRound(NSMakeRect(NSMaxX(track) - 5, NSMidY(track) - 5, 10, 10), 5, rgb(kText, 1)); // la poignée
}

@end

// ---------------------------------------------------------------------------
// L'onde du mélange complet, et derrière elle le spectre de ce qu'on entend, égaliseur compris.
// Une vue à part : seule à être redessinée en continu.
// ---------------------------------------------------------------------------
#define WAVE_POINTS 240
#define WAVE_BARS   59

static const unsigned kSpectrumLow = 0x3a2bb8, kSpectrumHigh = 0xff4fa8; // du violet, en bas, au rose
static const float kSpectrumFall = 1.1f; // hauteurs d'image par seconde, quand une barre retombe

@interface kssPlayerWave : NSView
{
    signed char points[WAVE_POINTS];
    float bars[WAVE_BARS];
    NSTimeInterval updated;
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
    BOOL changed = memcmp(points, fresh, sizeof(points)) != 0;
    memcpy(points, fresh, sizeof(points));
    
    // Les barres montent d'un coup et retombent en douceur
    float heights[WAVE_BARS];
    if ([soundSpectrum readBars:heights count:WAVE_BARS])
    {
        NSTimeInterval now = [[NSProcessInfo processInfo] systemUptime];
        float fall = kSpectrumFall * (float)MIN(now - updated, 0.5);
        updated = now;
        for (int i = 0; i < WAVE_BARS; i++)
        {
            float height = MAX(heights[i], bars[i] - fall);
            if (height != bars[i]) changed = YES;
            bars[i] = height;
        }
    }
    if (changed) [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    [rgb(kDark, 1) set];
    NSRectFill(b);
    
    // Le spectre : graves à gauche, aigus à droite
    NSBezierPath *spectrum = [NSBezierPath bezierPath];
    CGFloat pitch = (b.size.width + 2) / WAVE_BARS;
    for (int i = 0; i < WAVE_BARS; i++)
    {
        CGFloat height = bars[i] * b.size.height;
        if (height >= 0.5) [spectrum appendBezierPathWithRect:NSMakeRect(i * pitch, b.size.height - height, pitch - 2, height)];
    }
    if (![spectrum isEmpty])
    {
        // Le dégradé suit la hauteur de l'image, pas celle des barres : le rose reste réservé aux plus hautes
        NSGradient *colors = [[NSGradient alloc] initWithStartingColor:rgb(kSpectrumHigh, 0.85) endingColor:rgb(kSpectrumLow, 0.85)];
        [NSGraphicsContext saveGraphicsState];
        [spectrum addClip];
        [colors drawFromPoint:NSMakePoint(0, 0) toPoint:NSMakePoint(0, b.size.height) options:0];
        [NSGraphicsContext restoreGraphicsState];
        [colors release];
    }
    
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
@interface kssPlayer (Dragging)
- (void)dragRows:(NSIndexSet *)rows from:(NSPoint)where event:(NSEvent *)event;
- (NSMenu *)menuOfRow:(NSInteger)row;
@end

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
    [self deselectAll:nil];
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

// Une liste vide parce que la recherche n'a rien trouvé : autant le dire
- (void)drawBackgroundInClipRect:(NSRect)clip
{
    [super drawBackgroundInClipRect:clip];
    if (tracks == nil || [tracks count]) return;
    [L(@"No song found") drawAtPoint:NSMakePoint(54, 9) withAttributes:textStyle(13, NO, kSoft)];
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
    
    // Durée, ou avancement si le morceau est en train de devenir un WAV
    double progress = [waveDrag progressOfTrack:track];
    BOOL writing = progress >= 0;
    NSString *length = writing ? [NSString stringWithFormat:@"WAV %.0f %%", progress * 100]
                               : timeText([[track objectForKey:@"trackDuration"] intValue]);
    NSDictionary *style = textStyle(11, NO, writing ? kAmber : now ? kGreen : kSoft);
    if (writing) fillRound(NSMakeRect(54, NSMaxY(r) - 4, (right - 54) * progress, 2), 1, rgb(kAmber, 1));
    NSSize size = [length sizeWithAttributes:style];
    [length drawAtPoint:NSMakePoint(right - size.width, round(middle - size.height / 2)) withAttributes:style];
    
    NSString *name = shownTitle([track objectForKey:@"trackTitle"]);
    style = textStyle(13, now, now ? kGreen : kText);
    CGFloat height = ceil([name sizeWithAttributes:style].height);
    [name drawInRect:NSMakeRect(54, round(middle - height / 2), right - 54 - (writing ? 72 : 56), height) withAttributes:style];
}

// Un clic reste l'affaire de NSTableView. Mais si la souris part avec la ligne, c'est le lecteur
// qui démarre le glisser : celui de NSTableView fait venir l'image de n'importe où.
- (void)mouseDown:(NSEvent *)event
{
    NSPoint start = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger row = [self rowAtPoint:start];
    // Cmd et maj ajoutent ou retirent des lignes : NSTableView sait faire
    NSEventModifierFlags keys = NSEventModifierFlagControl | NSEventModifierFlagCommand | NSEventModifierFlagShift;
    if (row < 0 || ([event modifierFlags] & keys))
    {
        [super mouseDown:event];
        return;
    }
    
    [[self window] makeFirstResponder:self];
    // Une ligne déjà choisie : on va peut-être tirer toute la sélection, on n'y touche pas encore
    if (![self isRowSelected:row]) [self selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    for (;;)
    {
        NSEvent *next = [[self window] nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp];
        if ([next type] == NSEventTypeLeftMouseUp)
        {
            [NSApp postEvent:next atStart:YES]; // un simple clic, ou un double : NSTableView le termine
            [super mouseDown:event];
            return;
        }
        NSPoint now = [self convertPoint:[next locationInWindow] fromView:nil];
        if (fabs(now.x - start.x) < 4 && fabs(now.y - start.y) < 4) continue; // la main a juste tremblé
        [(kssPlayer *)[self target] dragRows:[self selectedRowIndexes] from:start event:event];
        return;
    }
}

// Clic droit : le menu de la ligne qui est sous la souris
- (NSMenu *)menuForEvent:(NSEvent *)event
{
    NSInteger row = [self rowAtPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
    if (row < 0 || row >= (NSInteger)[tracks count]) return nil;
    if (![self isRowSelected:row]) [self selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    return [(kssPlayer *)[self target] menuOfRow:row];
}

// Entrée joue la ligne choisie (la première, s'il y en a plusieurs)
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
- (void)sendTimes;
- (void)showSearch:(NSString *)text;
@end

@interface NSObject (kssPlayerCoordinator)
- (void)setSongTime:(NSInteger)seconds fadeOut:(NSInteger)fade; // mainMenu.m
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
    [back registerForDraggedTypes:[NSArray arrayWithObject:NSPasteboardTypeFileURL]];
    [window setContentView:back];
    [window setTitle:@"KSS X"];
    [window setReleasedWhenClosed:NO];
    [window setMinSize:NSMakeSize(470, 340 + kSearchH)];
    [window setBackgroundColor:rgb(kBack, 1)];
#ifdef __APPLE__
    [window setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]];
    [window setTitlebarAppearsTransparent:YES];
    [back setWantsLayer:YES];
#endif
    
    display = [[[kssPlayerDisplay alloc] initWithFrame:NSMakeRect(kMargin, 10, w - kMargin * 2, kDisplayH)] autorelease];
    [display setAutoresizingMask:NSViewWidthSizable];
    [display setTarget:self];
    [back addSubview:display];
    
    wave = [[[kssPlayerWave alloc] initWithFrame:NSMakeRect(14, 52, w - kMargin * 2 - 28, 44)] autorelease];
    [wave setAutoresizingMask:NSViewWidthSizable];
    [display addSubview:wave];
    
    [self addButton:NSMakeRect(kMargin, kControlsY + 4, 36, 36) face:FacePrevious title:L(@"Previous") action:@selector(previous:) right:NO];
    playButton = [self addButton:NSMakeRect(kMargin + 44, kControlsY, 44, 44) face:FacePlay title:L(@"Play / Pause") action:@selector(togglePause:) right:NO];
    [self addButton:NSMakeRect(kMargin + 96, kControlsY + 4, 36, 36) face:FaceNext title:L(@"Next") action:@selector(next:) right:NO];
    
    CGFloat y = kControlsY + 10, x = w - kMargin;
    [self addButton:NSMakeRect(x -= 52, y, 52, 24) face:FaceText title:L(@"OPEN") action:@selector(openFromButton:) right:YES];
    mixerButton = [self addButton:NSMakeRect(x -= 64, y, 58, 24) face:FaceText title:L(@"MIXER") action:@selector(showMixingDesk:) right:YES];
    kssPlayerButton *toggle = [self addButton:NSMakeRect(x -= 96, y, 90, 24) face:FaceText title:L(@"IGNORE TIME") action:@selector(respectTime:) right:YES];
    [toggle setToolTip:L(@"Ignore the playlist time: the song plays until you change it")];
    kssPlayerButton *randomButton = [self addButton:NSMakeRect(x -= 90, y, 84, 24) face:FaceText title:L(@"RANDOMIZE") action:@selector(randomize:) right:YES];
    
    // Comme à la dernière session
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    m_randomize = [defaults boolForKey:@"playerRandomize"];
    m_respectTime = [defaults boolForKey:@"playerIgnoreTime"];
    [randomButton setLit:m_randomize];
    [toggle setLit:m_respectTime];
    
    // Recherche, en haut de la liste
    searchField = [[[NSSearchField alloc] initWithFrame:NSMakeRect(kMargin + 10, kListY + 9, w - kMargin * 2 - 20, 24)] autorelease];
    [searchField setAutoresizingMask:NSViewWidthSizable];
    [searchField setFont:[NSFont systemFontOfSize:12]];
    [searchField setFocusRingType:NSFocusRingTypeNone];
    [[searchField cell] setPlaceholderString:L(@"Search a song")];
    [[searchField cell] setSendsWholeSearchString:NO];
    [searchField setTarget:self];
    [searchField setAction:@selector(searchChanged:)]; // la croix qui efface passe par là
    [searchField setDelegate:(id)self];
    [back addSubview:searchField];
    
    NSRect list = NSMakeRect(kMargin + 2, kListY + 6 + kSearchH, w - kMargin * 2 - 4, all.size.height - kListY - kSearchH - kMargin - 12);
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
    [table setAllowsMultipleSelection:YES];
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
    [center addObserver:self selector:@selector(waveProgressed:) name:waveDragProgressed object:nil];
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
    [searchField setDelegate:nil];
    [searchField setTarget:nil];
    [table setDataSource:nil];
    [table showTracks:nil];
    [shownTracks release];
    [searched release];
    [m3uArray release];
    [super dealloc];
}

- (void)showWindow:(id)sender
{
    [super showWindow:sender];
    [self scheduleWave];
}

// Barre d'espace : pause. Sauf dans un champ de texte ou un panneau d'enregistrement, où elle doit écrire une espace.
// Cmd-F : la recherche, quand le lecteur est au premier plan.
- (void)setupEventMonitor
{
    if (self.eventMonitor) [NSEvent removeMonitor:self.eventMonitor];
    
    self.eventMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown
                                          handler:^NSEvent * _Nullable(NSEvent *event) {
        if ([[event characters] isEqualToString:@" "] && [NSApp modalWindow] == nil && ![[[event window] firstResponder] isKindOfClass:[NSText class]])
        {
            if (![event isARepeat]) [self togglePause:nil];
            return nil;
        }
        NSEventModifierFlags keys = NSEventModifierFlagControl | NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption;
        if ([event window] == [self window] && ([event modifierFlags] & keys) == NSEventModifierFlagCommand &&
            [[event charactersIgnoringModifiers] isEqualToString:@"f"])
        {
            [searchField selectText:nil];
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
    [display showElapsed:secondPlayed of:trackDuration + trackFade endless:m_respectTime];
}

- (void)showState
{
    [playButton setFace:paused ? FacePlay : FacePause];
    [table showPlaying:[self rowOfItem:selectedPlayListItem] paused:paused];
    [self showTime];
    [self updateNowPlaying];
    [self scheduleWave];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView
{
    return [shownTracks count];
}

// Le texte lu par VoiceOver ; à l'écran, c'est kssPlayerTable qui dessine
- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
    if (row < 0 || row >= (NSInteger)[shownTracks count]) return @"";
    NSDictionary *track = [shownTracks objectAtIndex:row];
    return [NSString stringWithFormat:@"%@, %@", shownTitle([track objectForKey:@"trackTitle"]), timeText([[track objectForKey:@"trackDuration"] intValue])];
}

#pragma mark Recherche

// La liste affichée peut être plus courte que la vraie : une ligne n'est pas toujours un numéro d'entrée.
// La lecture, elle, suit toujours la vraie liste.
- (NSInteger)itemOfRow:(NSInteger)row
{
    if (row < 0 || row >= (NSInteger)[shownTracks count]) return -1;
    NSUInteger item = [m3uArray indexOfObjectIdenticalTo:[shownTracks objectAtIndex:row]];
    return item == NSNotFound ? -1 : (NSInteger)item;
}

- (NSInteger)rowOfItem:(NSInteger)item
{
    if (item < 0 || item >= (NSInteger)[m3uArray count]) return -1;
    NSUInteger row = [shownTracks indexOfObjectIdenticalTo:[m3uArray objectAtIndex:item]];
    return row == NSNotFound ? -1 : (NSInteger)row;
}

// Tous les mots doivent être dans le titre, dans n'importe quel ordre, sans regarder majuscules ni accents
static BOOL titleMatches(NSString *title, NSArray *words)
{
    NSStringCompareOptions options = NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch | NSWidthInsensitiveSearch;
    for (NSString *word in words)
        if ([word length] && (title == nil || [title rangeOfString:word options:options].location == NSNotFound)) return NO;
    return YES;
}

- (void)showSearch:(NSString *)text
{
    NSArray *selection = [shownTracks objectsAtIndexes:[table selectedRowIndexes]];
    NSArray *words = [text componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray *found = [NSMutableArray array];
    for (NSDictionary *track in m3uArray)
        if (titleMatches(shownTitle([track objectForKey:@"trackTitle"]), words)) [found addObject:track];
    
    NSString *copy = [text copy];
    [searched release];
    searched = copy;
    NSArray *old = shownTracks;
    shownTracks = m3uArray ? [found retain] : nil;
    [table showTracks:shownTracks];
    [table showPlaying:[self rowOfItem:selectedPlayListItem] paused:paused];
    
    // Ce qui était choisi le reste, si la recherche le montre encore. Sinon : le morceau en cours.
    NSMutableIndexSet *rows = [NSMutableIndexSet indexSet];
    for (NSDictionary *track in selection)
    {
        NSUInteger row = [shownTracks indexOfObjectIdenticalTo:track];
        if (row != NSNotFound) [rows addIndex:row];
    }
    NSInteger playing = [self rowOfItem:selectedPlayListItem];
    if ([rows count] == 0 && playing >= 0) [rows addIndex:playing];
    if ([rows count])
    {
        [table selectRowIndexes:rows byExtendingSelection:NO];
        [table scrollRowToVisible:[rows firstIndex]];
    }
    [old release];
}

- (void)searchChanged:(id)sender
{
    NSString *text = [searchField stringValue];
    if (![text isEqualToString:(searched ? searched : @"")]) [self showSearch:text];
}

- (void)controlTextDidChange:(NSNotification *)notification
{
    [self searchChanged:nil];
}

// Entrée joue le premier trouvé, flèche bas passe dans la liste, Échap efface la recherche
- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command
{
    if (control != searchField) return NO;
    [self searchChanged:nil];
    
    if (sel_isEqual(command, @selector(cancelOperation:)))
    {
        [searchField setStringValue:@""];
        [self searchChanged:nil];
    }
    else if (sel_isEqual(command, @selector(insertNewline:)))
    {
        if ([searched length] == 0 || [shownTracks count] == 0) return YES;
        [table deselectAll:nil];
        [self playItem:[self itemOfRow:0]];
    }
    else if (sel_isEqual(command, @selector(moveDown:)))
    {
        if ([shownTracks count] == 0) return YES;
        if ([table selectedRow] < 0) [table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    }
    else return NO;
    
    [[self window] makeFirstResponder:table]; // la barre d'espace redevient pause
    return YES;
}

#pragma mark Glisser vers le Finder

- (void)waveProgressed:(NSNotification *)notification
{
    [table setNeedsDisplay:YES];
}

// L'étiquette d'un morceau qu'on tire : le nom du fichier à venir
- (NSImage *)labelWithName:(NSString *)name
{
    NSDictionary *style = textStyle(12, YES, kText);
    NSSize size = NSMakeSize(MIN(ceil([name sizeWithAttributes:style].width), 260) + 24, 26);
    return [NSImage imageWithSize:size flipped:YES drawingHandler:^BOOL(NSRect b) {
        fillRound(b, 6, rgb(kGreen, 1));
        fillRound(NSInsetRect(b, 1, 1), 5, rgb(kPanel, 1));
        [name drawInRect:NSMakeRect(12, 5, b.size.width - 24, 17) withAttributes:style];
        return YES;
    }];
}

// Appelée par la liste quand on tire des lignes. where : l'endroit du clic, dans la liste
- (void)dragRows:(NSIndexSet *)rows from:(NSPoint)where event:(NSEvent *)event
{
    NSMutableArray *items = [NSMutableArray array];
    NSRect visible = [table visibleRect];
    NSInteger grabbed = [table rowAtPoint:where], leader = 0;
    BOOL voices = ([NSEvent modifierFlags] & NSEventModifierFlagOption) != 0; // Option : un dossier, avec un WAV par voix
    
    for (NSUInteger row = [rows firstIndex]; row != NSNotFound && row < [shownTracks count]; row = [rows indexGreaterThanIndex:row])
    {
        NSDictionary *track = [shownTracks objectAtIndex:row];
        int seconds = [[track objectForKey:@"trackDuration"] intValue];
        if (seconds <= 0) seconds = (int)[_coordinator defaultPlayTime]; // comme à la lecture
        // Le numéro est la place dans la liste entière, même si la recherche n'en montre qu'une partie
        NSString *name = [m3uParser nameOfTrack:track number:[m3uArray indexOfObjectIdenticalTo:track] + 1 of:[m3uArray count]];
        id<NSPasteboardWriting> writer = [waveDrag writerForTrack:track name:name duration:seconds
                                                             fade:[m3uParser fadeOfTrack:track duration:seconds] voices:voices];
        if (writer == nil) continue;
        
        // L'étiquette part du titre ; si on a cliqué plus loin sur la ligne, elle part de sous la souris.
        // Un morceau hors de vue part de la ligne qu'on tire.
        NSImage *image = [self labelWithName:[NSString stringWithFormat:(voices ? L(@"%@  (voices)") : @"%@.wav"), name]];
        NSSize size = [image size];
        NSRect line = [table rectOfRow:row];
        if (!NSIntersectsRect(line, visible)) line = [table rectOfRow:grabbed];
        NSRect frame = NSMakeRect(54 - 12, NSMidY(line) - size.height / 2, size.width, size.height);
        if (where.x < NSMinX(frame) || where.x > NSMaxX(frame)) frame.origin.x = where.x - size.width / 2;
        
        NSDraggingItem *item = [[[NSDraggingItem alloc] initWithPasteboardWriter:writer] autorelease];
        [item setDraggingFrame:frame contents:image];
        if ((NSInteger)row == grabbed) leader = [items count];
        [items addObject:item];
    }
    if ([items count] == 0) return;
    
    NSDraggingSession *session = [table beginDraggingSessionWithItems:items event:event source:(id)self];
    if ([items count] > 1)
    {
        [session setDraggingFormation:NSDraggingFormationPile]; // en paquet sous la souris
        [session setDraggingLeaderIndex:leader];
    }
}

// Une copie vers les autres applications, rien dans KSS-X
- (NSDragOperation)draggingSession:(NSDraggingSession *)session sourceOperationMaskForDraggingContext:(NSDraggingContext)context
{
    return context == NSDraggingContextOutsideApplication ? NSDragOperationCopy : NSDragOperationNone;
}

- (NSMenu *)menuOfRow:(NSInteger)row
{
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    [menu setAutoenablesItems:NO];
    NSDictionary *track = [shownTracks objectAtIndex:row];
    for (int score = 0; score < 2; score++)
    {
        NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:score ? L(@"Show Score") : L(@"Show Tracker") action:@selector(showTracker:) keyEquivalent:@""] autorelease];
        [item setTarget:self];
        [item setTag:score];
        [item setRepresentedObject:track];
        [item setEnabled:[trackerWindow canShow:track]];
        [menu addItem:item];
    }
    [menu addItem:[NSMenuItem separatorItem]];
    NSMutableArray *chosen = [NSMutableArray array]; // toute la sélection
    NSIndexSet *rows = [table selectedRowIndexes];
    for (NSUInteger i = [rows firstIndex]; i != NSNotFound && i < [shownTracks count]; i = [rows indexGreaterThanIndex:i])
        if ([trackerWindow canShow:[shownTracks objectAtIndex:i]]) [chosen addObject:[shownTracks objectAtIndex:i]];
    NSMenuItem *midi = [[[NSMenuItem alloc] initWithTitle:L(@"Export as MIDI…") action:@selector(exportMidi:) keyEquivalent:@""] autorelease];
    [midi setTarget:self];
    [midi setRepresentedObject:chosen];
    [midi setEnabled:[chosen count] > 0];
    [menu addItem:midi];
    return menu;
}

- (void)showTracker:(id)sender
{
    [trackerWindow show:[sender representedObject] of:m3uArray asScore:[sender tag] == 1];
}

- (void)exportMidi:(id)sender
{
    [trackerWindow exportMidi:[sender representedObject] of:m3uArray];
}

#pragma mark Lecture

- (int)aleatoire:(int)max
{
    return arc4random_uniform(max + 1); // de 0 à max inclus
}

// Avec IGNORE TIME, le moteur ne doit pas baisser le son
- (void)sendTimes
{
    [_coordinator setSongTime:(m_respectTime ? 0 : trackDuration) fadeOut:(m_respectTime ? 0 : trackFade)];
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
    trackFade = [m3uParser fadeOfTrack:track duration:trackDuration];
    
    [_coordinator setfile:file];
    [_coordinator setTrack:[number intValue]]; // relance aussi la lecture après une pause
    [self sendTimes];
    paused = false;
    
    // Un changement de morceau ne défait pas une sélection en cours
    NSInteger row = [self rowOfItem:item]; // -1 si la recherche le cache
    if (row >= 0)
    {
        if ([table numberOfSelectedRows] <= 1) [table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
        [table scrollRowToVisible:row];
    }
    [display showTitle:shownTitle(title)
                  file:[NSString stringWithFormat:L(@"%@  -  track %@"), [file lastPathComponent], number]];
    [self showState];
    [trackerWindow songStarted:track of:m3uArray];
}

- (IBAction)onDoubleClick:(id)sender
{
    // Un double-clic sous le dernier morceau ne désigne rien
    BOOL mouse = [[NSApp currentEvent] type] == NSEventTypeLeftMouseUp;
    NSUInteger first = [[table selectedRowIndexes] firstIndex];
    [self playItem:[self itemOfRow:(mouse ? [table clickedRow] : first == NSNotFound ? -1 : (NSInteger)first)]];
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
    [[NSUserDefaults standardUserDefaults] setBool:m_randomize forKey:@"playerRandomize"];
    if ([sender isKindOfClass:[kssPlayerButton class]]) [sender setLit:m_randomize];
}

- (IBAction)respectTime:(id)sender
{
    m_respectTime = !m_respectTime;
    [[NSUserDefaults standardUserDefaults] setBool:m_respectTime forKey:@"playerIgnoreTime"];
    [self sendTimes];
    if ([sender isKindOfClass:[kssPlayerButton class]]) [sender setLit:m_respectTime];
    [self showTime];
}

- (void)timeUpdated
{
    secondPlayed++;
    if (secondPlayed >= trackDuration + trackFade && !m_respectTime) [self next:nil];
    else [self showTime];
}

// De l'afficheur : la barre a été lâchée ici
- (void)seekTo:(int)seconds
{
    if (selectedPlayListItem < 0) return;
    [_coordinator seekTo:seconds];
}

- (void)songMoved:(int)seconds
{
    secondPlayed = seconds;
    [display landed];
    [self showTime];
    [self updateNowPlaying];
}

- (void)resetTime
{
    [display landed];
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

// Fichiers venus du Finder, du Dock ou lâchés sur la fenêtre. On n'en joue qu'un : une liste d'abord,
// puis un zip, puis une musique. Lâcher Jeu.k3u et Jeu.kss ensemble ouvre donc la liste.
// Des VGM, eux, s'ouvrent tous : chacun ne contient qu'un morceau.
- (void)openFiles:(NSArray *)paths
{
    NSString *chosen = nil;
    for (NSString *extension in [NSArray arrayWithObjects:@"k3u", @"m3u", @"zip", @"", nil])
        for (NSString *path in paths)
            if (chosen == nil && ([extension length] == 0 || [[path pathExtension] caseInsensitiveCompare:extension] == NSOrderedSame)) chosen = path;
    if (chosen == nil) return;
    
    if ([[self window] isMiniaturized]) [[self window] deminiaturize:nil];
    [self showWindow:nil]; // elle était peut-être fermée
    if ([m3uParser isVgm:chosen] && [paths count] > 1)
    {
        NSMutableArray *songs = [NSMutableArray array];
        for (NSString *path in [paths sortedArrayUsingSelector:@selector(localizedStandardCompare:)])
            if ([m3uParser isVgm:path]) [songs addObject:path];
        m3uParser *parser = [[[m3uParser alloc] init] autorelease];
        [self openList:[parser listOfVgm:songs] skipped:[parser skipped]];
        return;
    }
    if ([self openPath:chosen])
        [[NSDocumentController sharedDocumentController] noteNewRecentDocumentURL:[NSURL fileURLWithPath:chosen]];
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
    [op setAllowedFileTypes:musicExtensions()];
    
    if (runPanel(op, musicFolder) == NSModalResponseOK)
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
    NSArray *skipped = nil; // les VGM que KSS-X ne sait pas jouer
    m3uParser *parser = [[[m3uParser alloc] init] autorelease];
    
    if ([extension isEqualToString:@"m3u"] || [extension isEqualToString:@"k3u"])
    {
        newList = [[parser parseM3uFile:musicPath] autorelease];
        skipped = [parser skipped];
        
        // Liste vide ou illisible : dans un zip, on se rabat sur la musique
        if ([newList count] == 0 && isZip)
        {
            NSArray *music = [KSSArchive filesInArchive:filePath withExtensions:
                              [NSArray arrayWithObjects:@"kss", @"mgs", @"bgm", @"mbm", @"mpk", @"opx", nil]];
            if ([music count]) newList = [self openKss:[music objectAtIndex:0]];
        }
        if ([newList count] == 0 && isZip && skipped == nil)
        {
            newList = [parser listOfVgm:[KSSArchive filesInArchive:filePath withExtensions:[NSArray arrayWithObjects:@"vgm", @"vgz", nil]]];
            skipped = [parser skipped];
        }
    }
    else if ([m3uParser isVgm:musicPath])
    {
        // Dans un zip : tous ceux qu'il contient
        newList = [parser listOfVgm:isZip ? [KSSArchive filesInArchive:filePath withExtensions:[NSArray arrayWithObjects:@"vgm", @"vgz", nil]]
                                          : [NSArray arrayWithObject:musicPath]];
        skipped = [parser skipped];
    }
    else newList = [self openKss:musicPath];
    
    return [self openList:newList skipped:skipped];
}

// Un morceau dont une puce manque ne sonnerait qu'à moitié : on ne le joue pas, et on dit pourquoi
- (void)explainSkipped:(NSArray *)skipped played:(BOOL)played
{
    NSMutableArray *chips = [NSMutableArray array];
    for (NSString *chip in skipped)
        if ([chip length] && ![chips containsObject:chip]) [chips addObject:chip];
    NSString *title = played ? [NSString stringWithFormat:LN(@"%d song was left out", @"%d songs were left out", [skipped count]), (int)[skipped count]]
                             : L(@"KSS-X can't play this file");
    NSString *message = [chips count] ? [NSString stringWithFormat:L(@"KSS-X plays the chips of the MSX. This one is missing: %@."),
                                         [chips componentsJoinedByString:@", "]]
                                      : L(@"The music file could not be read.");
    [darkAlert runWithTitle:title message:message notes:nil buttons:[NSArray arrayWithObject:L(@"OK")]];
}

// Remplace la liste, et joue son premier morceau
- (BOOL)openList:(NSMutableArray *)newList skipped:(NSArray *)skipped
{
    if ([newList count] == 0)
    {
        if ([skipped count]) [self explainSkipped:skipped played:NO];
        else NSBeep();
        return NO;
    }
    
    [newList retain];
    selectedPlayListItem = -1;
    NSMutableArray *oldList = m3uArray;
    m3uArray = newList;
    [searchField setStringValue:@""]; // nouvelle liste : on la montre en entier
    [self showSearch:@""];
    [oldList release];
    
    [self playItem:0];
    if ([skipped count]) [self explainSkipped:skipped played:YES];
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
                         [NSNumber numberWithInt:-1], @"trackFadeOut", nil]];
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
        [info setObject:shownTitle(title) forKey:MPMediaItemPropertyTitle];
        if (file) [info setObject:file forKey:MPMediaItemPropertyAlbumTitle];
        [info setObject:[NSNumber numberWithDouble:trackDuration + trackFade] forKey:MPMediaItemPropertyPlaybackDuration];
        [info setObject:[NSNumber numberWithDouble:secondPlayed] forKey:MPNowPlayingInfoPropertyElapsedPlaybackTime];
        [info setObject:[NSNumber numberWithDouble:(paused ? 0.0 : 1.0)] forKey:MPNowPlayingInfoPropertyPlaybackRate];
        
        MPNowPlayingInfoCenter *center = [MPNowPlayingInfoCenter defaultCenter];
        center.nowPlayingInfo = info;
        center.playbackState = paused ? MPNowPlayingPlaybackStatePaused : MPNowPlayingPlaybackStatePlaying;
    }
}

@end
