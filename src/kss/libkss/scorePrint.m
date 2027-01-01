#import "scorePrint.h"
#import "scoreView.h"
#import "localized.h"

static const CGFloat kMargin = 20, kLabelW = 64, kNameField = 196, kRowH = 30, kFieldH = 24, kButtonH = 28;
enum { kMostRows = 10 };

static NSColor *rgb(int hex, CGFloat alpha)
{
    return [NSColor colorWithCalibratedRed:((hex >> 16) & 255) / 255.0
                                     green:((hex >> 8) & 255) / 255.0
                                      blue:(hex & 255) / 255.0 alpha:alpha];
}

static NSDictionary *textStyle(CGFloat size, BOOL bold, int color)
{
    return [NSDictionary dictionaryWithObjectsAndKeys:
            bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size], NSFontAttributeName,
            rgb(color, 1), NSForegroundColorAttributeName, nil];
}

static void fillRound(NSRect rect, CGFloat radius, NSColor *color)
{
    [color set];
    [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] fill];
}

// ---------------------------------------------------------------------------
@interface scorePrintPanel : NSPanel
@end

@implementation scorePrintPanel
- (BOOL)canBecomeKeyWindow { return YES; }
@end

// ---------------------------------------------------------------------------
// La fenêtre (vue retournée : y descend)
// ---------------------------------------------------------------------------
@interface scorePrintView : NSView
{
    @public
    const SHEET *sheet;
    NSMutableArray *fields;     // le titre, le sous-titre, puis une voix après l'autre
    int  columns, rows;
    CGFloat labelW;             // devant le titre et le sous-titre
    int  pressed;               // 0 : aucun, 1 : imprimer, 2 : annuler
    BOOL inside;
}
- (id)initWithSheet:(const SHEET *)aSheet title:(NSString *)title subtitle:(NSString *)subtitle names:(NSDictionary *)names;
- (NSString *)textOf:(int)field;
@end

@implementation scorePrintView

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

- (void)dealloc
{
    for (NSTextField *field in fields) [field setDelegate:nil];
    [fields release];
    [super dealloc];
}

- (NSRect)boxOf:(int)field
{
    if (field < 2) return NSMakeRect(kMargin + labelW, 52 + field * 34, NSWidth([self bounds]) - kMargin * 2 - labelW, kFieldH);
    const int v = field - 2;
    const CGFloat y = 160 + (v % rows) * kRowH;
    if (columns == 1) return NSMakeRect(kMargin + labelW, y, NSWidth([self bounds]) - kMargin * 2 - labelW, kFieldH); // sous les deux autres
    return NSMakeRect(kMargin + (v / rows) * (kLabelW + kNameField + kMargin) + kLabelW, y, kNameField, kFieldH);
}

- (void)add:(NSString *)text holder:(NSString *)holder
{
    const NSRect box = [self boxOf:(int)[fields count]];
    NSTextField *field = [[[NSTextField alloc] initWithFrame:NSInsetRect(box, 5, 3)] autorelease];
    [field setBordered:NO];
    [field setBezeled:NO];
    [field setDrawsBackground:YES];
    [field setBackgroundColor:rgb(0x0d0f12, 1)];
    [field setTextColor:rgb(0xf2f4f7, 1)];
    [field setFont:[NSFont systemFontOfSize:12]];
    [field setFocusRingType:NSFocusRingTypeNone];
    [field setStringValue:text ? text : @""];
    [[field cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    [[field cell] setScrollable:YES];
#ifdef __APPLE__
    [field setPlaceholderString:holder];
#endif
    [field setDelegate:(id)self];
    [self addSubview:field];
    if ([fields count]) [[fields lastObject] setNextKeyView:field];
    [fields addObject:field];
}

- (id)initWithSheet:(const SHEET *)aSheet title:(NSString *)title subtitle:(NSString *)subtitle names:(NSDictionary *)names
{
    columns = MAX(1, MIN(3, (aSheet->voice_count + kMostRows - 1) / kMostRows));
    rows = (aSheet->voice_count + columns - 1) / columns;
    const CGFloat width = MAX(440, kMargin + columns * (kLabelW + kNameField + kMargin));
    self = [super initWithFrame:NSMakeRect(0, 0, width, 160 + rows * kRowH + 14 + kButtonH + kMargin)];
    if (self == nil) return nil;
    columns = MAX(1, MIN(3, (aSheet->voice_count + kMostRows - 1) / kMostRows));
    rows = (aSheet->voice_count + columns - 1) / columns;
    sheet = aSheet;
    fields = [[NSMutableArray alloc] init];
    labelW = MAX(kLabelW, ceil(MAX([L(@"Title") sizeWithAttributes:textStyle(12, NO, 0)].width, [L(@"Subtitle") sizeWithAttributes:textStyle(12, NO, 0)].width)) + 14);
    [self add:title holder:@""];
    [self add:subtitle holder:@""];
    for (int v = 0; v < sheet->voice_count; v++)
    {
        NSString *usual = scoreVoiceName(sheet->voices[v].chip, sheet->voices[v].number), *given = [names objectForKey:usual];
        [self add:given ? given : usual holder:@""];
    }
    [[fields lastObject] setNextKeyView:[fields objectAtIndex:0]];
    return self;
}

- (NSString *)textOf:(int)field
{
    return [[[fields objectAtIndex:field] stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

#pragma mark Les boutons

- (NSString *)nameOfButton:(int)button { return button == 1 ? L(@"Print…") : L(@"Cancel"); }

- (NSRect)rectOfButton:(int)button
{
    CGFloat right = NSWidth([self bounds]) - kMargin;
    for (int b = 1; b <= 2; b++)
    {
        const CGFloat w = MAX(90, ceil([[self nameOfButton:b] sizeWithAttributes:textStyle(11, YES, 0)].width) + 32);
        right -= w;
        if (b == button) return NSMakeRect(right, NSHeight([self bounds]) - kMargin - kButtonH, w, kButtonH);
        right -= 8;
    }
    return NSZeroRect;
}

- (int)buttonAt:(NSEvent *)event
{
    const NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    for (int b = 1; b <= 2; b++) if (NSPointInRect(p, [self rectOfButton:b])) return b;
    return 0;
}

- (void)mouseDown:(NSEvent *)event
{
    pressed = [self buttonAt:event];
    inside = YES;
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)event
{
    inside = [self buttonAt:event] == pressed;
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event
{
    const int button = pressed;
    pressed = 0;
    [self setNeedsDisplay:YES];
    if (button && [self buttonAt:event] == button) [NSApp stopModalWithCode:button];
}

// Entrée imprime et Échap renonce, même pendant qu'on écrit
- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command
{
    if (command == @selector(insertNewline:)) { [[self window] makeFirstResponder:self]; [NSApp stopModalWithCode:1]; return YES; }
    if (command == @selector(cancelOperation:)) { [NSApp stopModalWithCode:2]; return YES; }
    return NO;
}

- (void)keyDown:(NSEvent *)event
{
    NSString *keys = [event charactersIgnoringModifiers];
    const unichar key = [keys length] ? [keys characterAtIndex:0] : 0;
    if (key == NSCarriageReturnCharacter || key == NSEnterCharacter) [NSApp stopModalWithCode:1];
    else if (key == 27) [NSApp stopModalWithCode:2];
    else [super keyDown:event];
}

- (void)drawRect:(NSRect)dirty
{
    [rgb(0x15181c, 1) set];
    NSRectFill([self bounds]);
    [L(@"Print the score") drawAtPoint:NSMakePoint(kMargin, 14) withAttributes:textStyle(16, YES, 0xf2f4f7)];
    [L(@"Names of the voices") drawAtPoint:NSMakePoint(kMargin, 132) withAttributes:textStyle(12, YES, 0xc3c9d2)];
    static const int lamps[] = { 0x3ddc84, 0x4aa8ff, 0xffb938, 0xffb938, 0xff7a59, 0xb48aff, 0xff6fb1 };
    for (int i = 0; i < (int)[fields count]; i++)
    {
        const NSRect box = [self boxOf:i];
        fillRound(box, 5, rgb(0x3c4047, 1));
        fillRound(NSInsetRect(box, 1, 1), 4, rgb(0x0d0f12, 1));
        NSString *label = i == 0 ? L(@"Title") : i == 1 ? L(@"Subtitle") : scoreVoiceName(sheet->voices[i - 2].chip, sheet->voices[i - 2].number);
        NSDictionary *style = i < 2 ? textStyle(12, NO, 0xc3c9d2) : textStyle(11, YES, lamps[sheet->voices[i - 2].chip]);
        const NSSize size = [label sizeWithAttributes:style];
        [label drawAtPoint:NSMakePoint(i < 2 || columns == 1 ? kMargin : NSMinX(box) - kLabelW, round(NSMidY(box) - size.height / 2)) withAttributes:style];
    }
    for (int b = 1; b <= 2; b++)
    {
        const NSRect r = [self rectOfButton:b];
        fillRound(r, 5, rgb(0x0d0f12, 1));
        fillRound(NSInsetRect(r, 1, 1), 4, rgb(b == 1 ? 0x3ddc84 : 0x31363e, pressed == b && inside ? 0.6 : 1));
        NSDictionary *style = textStyle(11, YES, b == 1 ? 0x101214 : 0xc3c9d2);
        const NSSize size = [[self nameOfButton:b] sizeWithAttributes:style];
        [[self nameOfButton:b] drawAtPoint:NSMakePoint(round(NSMidX(r) - size.width / 2), round(NSMidY(r) - size.height / 2)) withAttributes:style];
    }
}

@end

// ---------------------------------------------------------------------------
@implementation scorePrint

// « NOM DU JEU [ Le morceau ] », comme dans beaucoup de listes : le morceau devient le titre, et le jeu le sous-titre
static void splitTitle(NSString *whole, NSString **title, NSString **subtitle)
{
    NSCharacterSet *blank = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    whole = [whole ? whole : @"" stringByTrimmingCharactersInSet:blank];
    *title = whole;
    *subtitle = @"";
    const NSRange open = [whole rangeOfString:@"[" options:NSBackwardsSearch];
    if (![whole hasSuffix:@"]"] || open.location == NSNotFound || open.location == 0) return;
    NSString *song = [[whole substringWithRange:NSMakeRange(NSMaxRange(open), [whole length] - NSMaxRange(open) - 1)] stringByTrimmingCharactersInSet:blank];
    NSString *game = [[whole substringToIndex:open.location] stringByTrimmingCharactersInSet:blank];
    if ([song length] == 0 || [game length] == 0) return;
    *title = song;
    *subtitle = game;
}

+ (void)printSheet:(const SHEET *)sheet title:(NSString *)whole key:(NSString *)key
{
    if (sheet == NULL || sheet->voice_count == 0) { NSBeep(); return; }
    scorePages *pages = [[[scorePages alloc] initWithSheet:sheet] autorelease];
    if (pages == nil) { NSBeep(); return; }
    sheet = pages->own; // le tracker peut changer de morceau pendant que cette fenêtre est ouverte
    
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSDictionary *kept = [[defaults dictionaryForKey:@"scorePrints"] objectForKey:key];
    if (![kept isKindOfClass:[NSDictionary class]]) kept = nil;
    NSString *title, *subtitle;
    splitTitle(whole, &title, &subtitle);
    if ([kept objectForKey:@"title"]) title = [kept objectForKey:@"title"], subtitle = [kept objectForKey:@"subtitle"];
    
    scorePrintView *view = [[[scorePrintView alloc] initWithSheet:sheet title:title subtitle:subtitle names:[kept objectForKey:@"names"]] autorelease];
    scorePrintPanel *window = [[[scorePrintPanel alloc] initWithContentRect:[view frame] styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO] autorelease];
    [window setReleasedWhenClosed:NO];
    [window setHidesOnDeactivate:NO];
    [window setTitle:@""];
    [window setBackgroundColor:rgb(0x15181c, 1)];
#ifdef __APPLE__
    [window setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]];
    [window setTitlebarAppearsTransparent:YES];
#endif
    [window setContentView:view];
    [window setInitialFirstResponder:[view->fields objectAtIndex:0]];
    [window center];
    [window makeFirstResponder:[view->fields objectAtIndex:0]];
    const NSInteger answer = [NSApp runModalForWindow:window];
    [window makeFirstResponder:view]; // ce qu'on était en train d'écrire compte aussi
    [window orderOut:nil];
    if (answer != 1) return;
    
    title = [view textOf:0];
    subtitle = [view textOf:1];
    NSMutableArray *names = [NSMutableArray array];
    NSMutableDictionary *given = [NSMutableDictionary dictionary];
    for (int v = 0; v < sheet->voice_count; v++)
    {
        NSString *usual = scoreVoiceName(sheet->voices[v].chip, sheet->voices[v].number), *name = [view textOf:v + 2];
        [names addObject:name];
        if (![name isEqualToString:usual]) [given setObject:name forKey:usual];
    }
    if (key)
    {
        NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:[defaults dictionaryForKey:@"scorePrints"]];
        [all setObject:[NSDictionary dictionaryWithObjectsAndKeys:title, @"title", subtitle, @"subtitle", given, @"names", nil] forKey:key];
        [defaults setObject:all forKey:@"scorePrints"];
    }
    [pages setTitle:title subtitle:subtitle names:names];
    
    NSPrintInfo *info = [[[NSPrintInfo sharedPrintInfo] copy] autorelease];
    [info setLeftMargin:40];
    [info setRightMargin:40];
    [info setTopMargin:40];
    [info setBottomMargin:36];
    [info setHorizontallyCentered:NO];
    [info setVerticallyCentered:NO];
    NSPrintOperation *operation = [NSPrintOperation printOperationWithView:pages printInfo:info];
    if ([title length]) [operation setJobTitle:title]; // le nom du PDF, si on enregistre plutôt que d'imprimer
#ifdef __APPLE__
    NSPrintPanel *panel = [operation printPanel];
    [panel setOptions:[panel options] | NSPrintPanelShowsPaperSize | NSPrintPanelShowsOrientation | NSPrintPanelShowsScaling | NSPrintPanelShowsPreview];
#endif
    [operation runOperation];
}

@end
