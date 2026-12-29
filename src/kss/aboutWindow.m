#import "aboutWindow.h"
#import "mixingDesk.h"
#import "localized.h"

static NSString * const kCopyright = @"Copyright 2006-2026 Alex Rouge";

static const CGFloat kWidth = 480, kHeight = 580, kMargin = 14, kHeaderH = 206, kFooterH = 38;

// ---------------------------------------------------------------------------
// Couleurs et outils, les mêmes que dans la table de mixage
// ---------------------------------------------------------------------------
static NSColor *rgb(int hex, CGFloat alpha)
{
    return [NSColor colorWithCalibratedRed:((hex >> 16) & 255) / 255.0
                                     green:((hex >> 8) & 255) / 255.0
                                      blue:(hex & 255) / 255.0 alpha:alpha];
}

static void drawCentered(NSString *text, CGFloat x, CGFloat y, CGFloat size, BOOL bold, int color)
{
    NSDictionary *style = [NSDictionary dictionaryWithObjectsAndKeys:
                           bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size], NSFontAttributeName,
                           rgb(color, 1), NSForegroundColorAttributeName, nil];
    [text drawAtPoint:NSMakePoint(round(x - [text sizeWithAttributes:style].width / 2), y) withAttributes:style];
}

// ---------------------------------------------------------------------------
// Le haut : l'onde de ce qui joue, qui passe derrière l'icône
// ---------------------------------------------------------------------------
#define WAVE_POINTS 240

@interface aboutHeader : NSView
{
    signed char points[WAVE_POINTS];
    NSImage  *icon;
    NSString *version;
    NSTimer  *timer;
}
- (void)start;
- (void)stop;
@end

@implementation aboutHeader

- (id)initWithFrame:(NSRect)frame
{
    self = [super initWithFrame:frame];
    if (self)
    {
        icon = [[NSImage imageNamed:@"NSApplicationIcon"] copy];
        [icon setSize:NSMakeSize(104, 104)];
        NSString *number = [[[NSBundle mainBundle] infoDictionary] objectForKey:@"CFBundleVersion"];
        number = [number stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        version = [[NSString alloc] initWithFormat:L(@"Version %@"), [number length] ? number : @"?"];
    }
    return self;
}

- (void)dealloc
{
    [timer invalidate];
    [icon release];
    [version release];
    [super dealloc];
}

- (BOOL)isOpaque { return YES; }

- (void)start
{
    [timer invalidate];
    timer = nil;
    if (![[self window] isVisible]) return;
    
    BOOL slow = NO;
#ifdef __APPLE__
    slow = !([[self window] occlusionState] & NSWindowOcclusionStateVisible);
#endif
    timer = [NSTimer timerWithTimeInterval:(slow ? 0.5 : 1.0 / 30) target:self selector:@selector(tick:) userInfo:nil repeats:NO];
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
}

- (void)stop
{
    [timer invalidate];
    timer = nil;
}

- (void)tick:(NSTimer *)aTimer
{
    timer = nil;
    signed char fresh[WAVE_POINTS];
    if ([mixingDesk mixWave:fresh count:WAVE_POINTS] && memcmp(points, fresh, sizeof(points)) != 0) // en pause : l'image se fige
    {
        memcpy(points, fresh, sizeof(points));
        [self setNeedsDisplay:YES];
    }
    [self start];
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    NSRectClip(b);
    [rgb(0x15181c, 1) set];
    NSRectFill(b);
    
    CGFloat middle = b.size.height - 70, step = b.size.width / (WAVE_POINTS - 1);
    NSBezierPath *line = [NSBezierPath bezierPath];
    for (int i = 0; i < WAVE_POINTS; i++)
    {
        NSPoint p = NSMakePoint(i * step, middle + points[i] * 44.0 / 127);
        if (i == 0) [line moveToPoint:p]; else [line lineToPoint:p];
    }
    NSBezierPath *area = [[line copy] autorelease];
    [area lineToPoint:NSMakePoint(b.size.width, middle)];
    [area lineToPoint:NSMakePoint(0, middle)];
    [area closePath];
    [rgb(0x3ddc84, 0.14) set];
    [area fill];
    [rgb(0x3ddc84, 0.85) set];
    [line setLineWidth:1.5];
    [line stroke];
    
    // Elle s'efface vers les bords
    NSGradient *fade = [[[NSGradient alloc] initWithStartingColor:rgb(0x15181c, 1) endingColor:rgb(0x15181c, 0)] autorelease];
    [fade drawInRect:NSMakeRect(0, 0, 110, b.size.height) angle:0];
    [fade drawInRect:NSMakeRect(b.size.width - 110, 0, 110, b.size.height) angle:180];
    
    [icon drawInRect:NSMakeRect(round(b.size.width / 2) - 52, middle - 52, 104, 104) fromRect:NSZeroRect
           operation:NSCompositingOperationSourceOver fraction:1];
    drawCentered(@"KSS-X", b.size.width / 2, 42, 22, YES, 0xf2f4f7);
    drawCentered(version, b.size.width / 2, 20, 12, NO, 0x3ddc84);
}

@end

// ---------------------------------------------------------------------------
// Le fond, le cadre des crédits et le copyright
// ---------------------------------------------------------------------------
@interface aboutBack : NSView
@end

@implementation aboutBack

- (BOOL)isOpaque { return YES; }

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    [rgb(0x15181c, 1) set];
    NSRectFill(b);
    [rgb(0x23272d, 1) set];
    NSRect panel = NSMakeRect(kMargin, kFooterH, b.size.width - kMargin * 2, b.size.height - kHeaderH - kFooterH);
    [[NSBezierPath bezierPathWithRoundedRect:panel xRadius:8 yRadius:8] fill];
    drawCentered(kCopyright, b.size.width / 2, 12, 11, NO, 0x8d95a0);
}

@end

// ---------------------------------------------------------------------------
@implementation aboutWindow

- (instancetype)initWithWindowNibName:(NSString *)nibName
{
    NSRect all = NSMakeRect(0, 0, kWidth, kHeight);
    NSWindow *window = [[[NSWindow alloc] initWithContentRect:all
                                                    styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                                      backing:NSBackingStoreBuffered
                                                        defer:YES] autorelease];
    self = [super initWithWindow:window];
    if (self)
    {
        [self setShouldCascadeWindows:NO];
        aboutBack *back = [[[aboutBack alloc] initWithFrame:all] autorelease];
        [window setTitle:L(@"About")];
        [window setReleasedWhenClosed:NO];
        [window setContentView:back];
        [window setBackgroundColor:rgb(0x15181c, 1)];
#ifdef __APPLE__
        [window setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]];
        [window setTitlebarAppearsTransparent:YES];
#endif
        header = [[[aboutHeader alloc] initWithFrame:NSMakeRect(0, kHeight - kHeaderH + 4, kWidth, kHeaderH - 4)] autorelease];
        [back addSubview:header];
        [back addSubview:[self creditsView:NSMakeRect(kMargin + 2, kFooterH + 6, kWidth - kMargin * 2 - 4, kHeight - kHeaderH - kFooterH - 12)]];
        [window center];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(closing:) name:NSWindowWillCloseNotification object:window];
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [header stop];
    [super dealloc];
}

- (void)showWindow:(id)sender
{
    [super showWindow:sender];
    [header start];
}

- (void)closing:(NSNotification *)notification
{
    [header stop];
}

// Échap ferme aussi
- (void)cancelOperation:(id)sender
{
    [[self window] close];
}

#pragma mark Crédits

// credits.rtf garde ses couleurs d'origine, noir sur blanc : c'est ici qu'on les adapte au fond sombre
- (NSAttributedString *)credits
{
    NSString *path = [[NSBundle mainBundle] pathForResource:@"credits" ofType:@"rtf"];
    if (path == nil) path = [[NSBundle mainBundle] pathForResource:@"Credits" ofType:@"rtf"];
    NSData *data = path ? [NSData dataWithContentsOfFile:path] : nil;
    NSMutableAttributedString *text = data ? [[[NSMutableAttributedString alloc] initWithRTF:data documentAttributes:NULL] autorelease] : nil;
    if ([text length] == 0) return nil;
    
    // Le grand titre « KSS-X » est déjà au-dessus
    NSRange first = [[text string] paragraphRangeForRange:NSMakeRange(0, 0)];
    NSString *title = [[[text string] substringWithRange:first] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([title isEqualToString:@"KSS-X"]) [text deleteCharactersInRange:first];
    
    // Titres en gras et en blanc, texte plus doux, licences plus discrètes
    [text beginEditing];
    NSUInteger at = 0, length = [text length];
    while (at < length)
    {
        NSRange run;
        NSFont *font = [text attribute:NSFontAttributeName atIndex:at longestEffectiveRange:&run inRange:NSMakeRange(at, length - at)];
        CGFloat size = font ? [font pointSize] : 12;
        BOOL bold = size > 12.5 || (font && ([[NSFontManager sharedFontManager] traitsOfFont:font] & NSBoldFontMask) != 0);
        [text addAttribute:NSFontAttributeName value:(bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size]) range:run];
        [text addAttribute:NSForegroundColorAttributeName value:rgb(bold ? 0xf2f4f7 : size < 11 ? 0x8d95a0 : 0xc3c9d2, 1) range:run];
        at = NSMaxRange(run);
    }
    [text endEditing];
    return text;
}

- (NSScrollView *)creditsView:(NSRect)frame
{
    NSScrollView *scroll = [[[NSScrollView alloc] initWithFrame:frame] autorelease];
    [scroll setHasVerticalScroller:YES];
    [scroll setAutohidesScrollers:YES];
    [scroll setBorderType:NSNoBorder];
    [scroll setDrawsBackground:YES];
    [scroll setBackgroundColor:rgb(0x23272d, 1)];
    
    NSSize size = [scroll contentSize];
    NSTextView *view = [[[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)] autorelease];
    [view setMinSize:size];
    [view setMaxSize:NSMakeSize(1e7, 1e7)];
    [view setVerticallyResizable:YES];
    [view setHorizontallyResizable:NO];
    [view setAutoresizingMask:NSViewWidthSizable];
    [[view textContainer] setWidthTracksTextView:YES];
    [view setTextContainerInset:NSMakeSize(8, 8)];
    [view setEditable:NO];
    [view setSelectable:YES]; // pour copier une adresse, et pour que les liens s'ouvrent
    [view setDrawsBackground:YES];
    [view setBackgroundColor:rgb(0x23272d, 1)];
    [view setLinkTextAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
                                 rgb(0x4fb7ff, 1), NSForegroundColorAttributeName,
                                 [NSCursor pointingHandCursor], NSCursorAttributeName, nil]];
    NSAttributedString *text = [self credits];
    if (text) [[view textStorage] setAttributedString:text];
    [scroll setDocumentView:view];
    return scroll;
}

@end
