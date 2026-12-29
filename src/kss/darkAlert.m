#import "darkAlert.h"
#import "localized.h"

static const CGFloat kWidth = 460, kMargin = 20, kTextX = 96, kButtonH = 28;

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

static CGFloat heightOf(NSString *text, NSDictionary *style, CGFloat width)
{
    if ([text length] == 0) return 0;
    NSAttributedString *string = [[[NSAttributedString alloc] initWithString:text attributes:style] autorelease];
    return ceil([string boundingRectWithSize:NSMakeSize(width, 10000) options:NSStringDrawingUsesLineFragmentOrigin].size.height) + 1;
}

// ---------------------------------------------------------------------------
@interface darkAlertWindow : NSPanel
@end

@implementation darkAlertWindow

- (BOOL)canBecomeKeyWindow { return YES; }

// Entrée et Échap répondent toujours, même si on a cliqué dans les notes
- (void)sendEvent:(NSEvent *)event
{
    if ([event type] == NSEventTypeKeyDown && [[self contentView] performKeyEquivalent:event]) return;
    [super sendEvent:event];
}

@end

// ---------------------------------------------------------------------------
// Le contenu (vue retournée : y descend)
// ---------------------------------------------------------------------------
@interface darkAlertView : NSView
{
    NSString *title, *message;
    NSArray  *buttons;
    CGFloat   titleH, messageH, notesH;
    NSInteger pressed;  // bouton tenu, -1 : aucun
    BOOL      inside;   // la souris est toujours dessus
}
- (id)initWithTitle:(NSString *)aTitle message:(NSString *)aMessage notes:(NSString *)notes buttons:(NSArray *)someButtons;
@end

@implementation darkAlertView

- (id)initWithTitle:(NSString *)aTitle message:(NSString *)aMessage notes:(NSString *)notes buttons:(NSArray *)someButtons
{
    self = [super initWithFrame:NSMakeRect(0, 0, kWidth, 100)];
    if (self == nil) return nil;
    title = [aTitle copy];
    message = [aMessage copy];
    buttons = [someButtons copy];
    pressed = -1;
    
    CGFloat textW = kWidth - kTextX - kMargin, notesW = kWidth - kMargin * 2;
    titleH = heightOf(title, textStyle(16, YES, 0), textW);
    messageH = heightOf(message, textStyle(12, NO, 0), textW);
    if ([notes length])
    {
        // Le cadre suit la longueur du texte, puis défile
        notesH = heightOf(notes, textStyle(12, NO, 0), notesW - 40) + 24;
        notesH = notesH < 60 ? 60 : notesH > 220 ? 220 : notesH;
    }
    [self setFrameSize:NSMakeSize(kWidth, [self notesY] + (notesH > 0 ? notesH + 18 : 0) + kButtonH + kMargin)];
    if (notesH > 0) [self addSubview:[self notesView:notes]];
    return self;
}

- (void)dealloc
{
    [title release];
    [message release];
    [buttons release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

- (CGFloat)notesY
{
    CGFloat text = 12 + titleH + 6 + messageH, icon = 8 + 60;
    return (text > icon ? text : icon) + 18;
}

- (NSRect)notesRect { return NSMakeRect(kMargin, [self notesY], kWidth - kMargin * 2, notesH); }

- (NSScrollView *)notesView:(NSString *)notes
{
    NSScrollView *scroll = [[[NSScrollView alloc] initWithFrame:NSInsetRect([self notesRect], 4, 4)] autorelease];
    [scroll setHasVerticalScroller:YES];
    [scroll setAutohidesScrollers:YES];
    [scroll setBorderType:NSNoBorder];
    [scroll setDrawsBackground:YES];
    [scroll setBackgroundColor:rgb(0x23272d, 1)];
    
    NSSize size = [scroll contentSize];
    NSTextView *text = [[[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)] autorelease];
    [text setMinSize:size];
    [text setMaxSize:NSMakeSize(1e7, 1e7)];
    [text setVerticallyResizable:YES];
    [text setHorizontallyResizable:NO];
    [text setAutoresizingMask:NSViewWidthSizable];
    [[text textContainer] setWidthTracksTextView:YES];
    [text setTextContainerInset:NSMakeSize(5, 6)];
    [text setEditable:NO];
    [text setDrawsBackground:YES];
    [text setBackgroundColor:rgb(0x23272d, 1)];
    [[text textStorage] setAttributedString:[[[NSAttributedString alloc] initWithString:notes attributes:textStyle(12, NO, 0xc3c9d2)] autorelease]];
    [scroll setDocumentView:text];
    return scroll;
}

#pragma mark Boutons

// Rangés à droite, le principal au bout
- (NSRect)rectOfButton:(NSInteger)button
{
    CGFloat right = kWidth - kMargin;
    for (NSInteger b = 0; b <= button; b++)
    {
        CGFloat w = ceil([[buttons objectAtIndex:b] sizeWithAttributes:textStyle(11, YES, 0)].width) + 32;
        if (w < 90) w = 90;
        right -= w;
        if (b == button) return NSMakeRect(right, [self bounds].size.height - kMargin - kButtonH, w, kButtonH);
        right -= 8;
    }
    return NSZeroRect;
}

- (NSInteger)buttonAt:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    for (NSInteger b = 0; b < (NSInteger)[buttons count]; b++) if (NSPointInRect(p, [self rectOfButton:b])) return b;
    return -1;
}

- (void)mouseDown:(NSEvent *)event
{
    pressed = [self buttonAt:event];
    inside = YES;
    if (pressed < 0) [[self window] makeFirstResponder:self];
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)event
{
    BOOL now = [self buttonAt:event] == pressed;
    if (pressed < 0 || now == inside) return;
    inside = now;
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event
{
    NSInteger button = pressed;
    pressed = -1;
    [self setNeedsDisplay:YES];
    if (button >= 0 && [self buttonAt:event] == button) [NSApp stopModalWithCode:button];
}

- (BOOL)performKeyEquivalent:(NSEvent *)event
{
    NSString *keys = [event charactersIgnoringModifiers];
    unichar key = [keys length] ? [keys characterAtIndex:0] : 0;
    if (key == NSCarriageReturnCharacter || key == NSEnterCharacter) [NSApp stopModalWithCode:0];
    else if (key == 27) [NSApp stopModalWithCode:[buttons count] - 1];
    else return [super performKeyEquivalent:event];
    return YES;
}

#pragma mark Dessin

- (void)drawRect:(NSRect)dirty
{
    [rgb(0x15181c, 1) set];
    NSRectFill([self bounds]);
    
    NSImage *icon = [NSImage imageNamed:@"NSApplicationIcon"];
    [icon drawInRect:NSMakeRect(kMargin, 8, 60, 60) fromRect:NSZeroRect
           operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    
    CGFloat textW = kWidth - kTextX - kMargin;
    [title drawInRect:NSMakeRect(kTextX, 12, textW, titleH) withAttributes:textStyle(16, YES, 0xf2f4f7)];
    [message drawInRect:NSMakeRect(kTextX, 12 + titleH + 6, textW, messageH) withAttributes:textStyle(12, NO, 0xc3c9d2)];
    if (notesH > 0) fillRound([self notesRect], 8, rgb(0x23272d, 1));
    
    for (NSInteger b = 0; b < (NSInteger)[buttons count]; b++)
    {
        NSRect r = [self rectOfButton:b];
        NSString *name = [buttons objectAtIndex:b];
        fillRound(r, 5, rgb(0x0d0f12, 1));
        fillRound(NSInsetRect(r, 1, 1), 4, rgb(b == 0 ? 0x3ddc84 : 0x31363e, pressed == b && inside ? 0.6 : 1));
        NSDictionary *style = textStyle(11, YES, b == 0 ? 0x101214 : 0xc3c9d2);
        NSSize size = [name sizeWithAttributes:style];
        [name drawAtPoint:NSMakePoint(round(NSMidX(r) - size.width / 2), round(NSMidY(r) - size.height / 2)) withAttributes:style];
    }
}

@end

// ---------------------------------------------------------------------------
@implementation darkAlert

+ (NSInteger)runWithTitle:(NSString *)title message:(NSString *)message notes:(NSString *)notes buttons:(NSArray *)buttons
{
    if ([buttons count] == 0) buttons = [NSArray arrayWithObject:L(@"OK")];
    darkAlertView *view = [[[darkAlertView alloc] initWithTitle:title message:message notes:notes buttons:buttons] autorelease];
    
    // Une barre de titre vide, comme les alertes de macOS : on peut déplacer la fenêtre, pas la fermer sans répondre
    darkAlertWindow *window = [[darkAlertWindow alloc] initWithContentRect:[view frame] styleMask:NSWindowStyleMaskTitled
                                                                   backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window setHidesOnDeactivate:NO];
    [window setTitle:@""];
    [window setBackgroundColor:rgb(0x15181c, 1)];
#ifdef __APPLE__
    [window setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]];
    [window setTitlebarAppearsTransparent:YES];
#endif
    [window setContentView:view];
    [window makeFirstResponder:view];
    [window center];
    
    [NSApp activateIgnoringOtherApps:YES]; // pour être sûr qu'on la voie, même au lancement
    NSInteger answer = [NSApp runModalForWindow:window];
    [window orderOut:nil];
    [window release];
    return answer >= 0 && answer < (NSInteger)[buttons count] ? answer : (NSInteger)[buttons count] - 1;
}

@end

#pragma mark Les panneaux Ouvrir et Enregistrer

NSString * const musicFolder = @"folderMusic";
NSString * const equalizerFolder = @"folderEqualizer";
NSString * const exportFolder = @"folderExport";

NSInteger runPanel(NSSavePanel *panel, NSString *folderKey)
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *folder = [defaults stringForKey:folderKey];
    BOOL isFolder = NO;
    
    // Chaque sorte de fichier retrouve son propre dossier
    if (folder && [[NSFileManager defaultManager] fileExistsAtPath:folder isDirectory:&isFolder] && isFolder)
        [panel setDirectoryURL:[NSURL fileURLWithPath:folder isDirectory:YES]];
    // Première fois : macOS proposerait le dernier dossier ouvert, donc souvent celui des musiques
    else if (![folderKey isEqualToString:musicFolder])
        [panel setDirectoryURL:[NSURL fileURLWithPath:[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) objectAtIndex:0] isDirectory:YES]];
    
    NSInteger answer = [panel runModal];
    if (answer == NSModalResponseOK)
    {
        // Un fichier : son dossier. Un dossier choisi : lui-même
        NSString *path = [[panel URL] path];
        BOOL choosesFolder = [panel isKindOfClass:[NSOpenPanel class]] && [(NSOpenPanel *)panel canChooseDirectories];
        [defaults setObject:(choosesFolder ? path : [path stringByDeletingLastPathComponent]) forKey:folderKey];
    }
    return answer;
}
