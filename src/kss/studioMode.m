#import "studioMode.h"
#import "localized.h"

static const int     kCoverColor = 0x2b2e33; // un peu plus clair que les fenêtres, pour qu'elles ressortent
static const CGFloat kGap    = 16;           // entre deux fenêtres
static const CGFloat kBorder = 24;           // le long des bords de l'écran
static const double  kFade   = 0.25;         // en secondes

// ---------------------------------------------------------------------------
// Le fond : il ne prend jamais le clavier et ne passe jamais devant, même si on clique dessus
// ---------------------------------------------------------------------------
@interface studioCover : NSWindow
@end

@implementation studioCover
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@interface studioCoverView : NSView
@end

@implementation studioCoverView

- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)shouldDelayWindowOrderingForEvent:(NSEvent *)event { return YES; }

- (void)mouseDown:(NSEvent *)event
{
#ifdef __APPLE__
    [NSApp preventWindowOrdering];
#endif
}

- (void)drawRect:(NSRect)dirty
{
    [[NSColor colorWithCalibratedRed:((kCoverColor >> 16) & 255) / 255.0
                               green:((kCoverColor >> 8) & 255) / 255.0
                                blue:(kCoverColor & 255) / 255.0 alpha:1] set];
    NSRectFill([self bounds]);
}

@end

// ---------------------------------------------------------------------------
// Une fenêtre rangée
// ---------------------------------------------------------------------------
@interface studioPlace : NSObject
{
    @public
    NSWindow *window;
    NSPoint   before;   // coin en haut à gauche ; la taille, elle, a pu changer entre-temps
    NSRect    frame;    // sa place dans le studio
}
@end

@implementation studioPlace
@end

// ---------------------------------------------------------------------------
// Rangement
// ---------------------------------------------------------------------------
static CGFloat overlapOf(NSRect a, NSRect b)
{
    NSRect both = NSIntersectionRect(a, b);
    return both.size.width * both.size.height;
}

// La meilleure place pour un rectangle à côté des autres : sans recouvrement si possible, et le plus groupé possible
static NSRect bestPlace(NSSize size, const NSRect *others, int count, NSRect area)
{
    // Positions essayées : les bords de l'écran, et contre chaque fenêtre déjà placée
    CGFloat xs[4 * 32 + 2], ys[4 * 32 + 2];
    int n = 0;
    xs[n] = NSMinX(area);              ys[n++] = NSMaxY(area) - size.height;
    xs[n] = NSMaxX(area) - size.width; ys[n++] = NSMinY(area);
    for (int i = 0; i < count && i < 32; i++)
    {
        NSRect o = others[i];
        xs[n] = NSMaxX(o) + kGap;              ys[n++] = NSMinY(o) - kGap - size.height;
        xs[n] = NSMinX(o);                     ys[n++] = NSMaxY(o) - size.height;
        xs[n] = NSMinX(o) - kGap - size.width; ys[n++] = NSMaxY(o) + kGap;
        xs[n] = NSMaxX(o) - size.width;        ys[n++] = NSMinY(o);
    }
    
    NSRect best = NSMakeRect(NSMinX(area), NSMaxY(area) - size.height, size.width, size.height), group = NSZeroRect;
    for (int i = 0; i < count; i++) group = i ? NSUnionRect(group, others[i]) : others[i];
    double lowest = -1;
    for (int i = 0; i < n; i++)
    {
        for (int j = 0; j < n; j++)
        {
            NSRect r = NSMakeRect(xs[i], ys[j], size.width, size.height);
            BOOL edge = i < 2 && j < 2; // une fenêtre plus grande que l'écran n'aura que ces places-là
            if (!edge && (NSMinX(r) < NSMinX(area) || NSMaxX(r) > NSMaxX(area) || NSMinY(r) < NSMinY(area) || NSMaxY(r) > NSMaxY(area))) continue;
            
            double hidden = 0;
            for (int k = 0; k < count; k++) hidden += overlapOf(r, others[k]);
            NSRect all = count ? NSUnionRect(group, r) : r;
            // D'abord ne rien cacher, puis un ensemble compact, et à égalité en haut à gauche
            double cost = hidden * 1000 + all.size.width * all.size.height + fabs(NSMinX(r) - NSMinX(area)) + fabs(NSMaxY(area) - NSMaxY(r));
            if (lowest >= 0 && cost >= lowest) continue;
            lowest = cost;
            best = r;
        }
    }
    return best;
}

// ---------------------------------------------------------------------------
@interface studioMode ()
- (void)toggle:(id)sender;
- (void)addMenuItem;
@end

static studioMode *sharedStudio = nil;

@implementation studioMode

+ (void)install
{
    if (sharedStudio) return;
    sharedStudio = [[studioMode alloc] init];
    [sharedStudio performSelector:@selector(addMenuItem) withObject:nil afterDelay:0]; // le menu principal n'est pas toujours prêt avant
}

+ (void)toggle
{
    [studioMode install];
    [sharedStudio toggle:nil];
}

- (id)init
{
    self = [super init];
    if (self)
    {
        covers = [[NSMutableArray alloc] init];
        places = [[NSMutableArray alloc] init];
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserver:self selector:@selector(windowShown:) name:NSWindowDidBecomeKeyNotification object:nil];
        [center addObserver:self selector:@selector(cameBack:) name:NSApplicationDidBecomeActiveNotification object:nil];
        [center addObserver:self selector:@selector(screensChanged:) name:NSApplicationDidChangeScreenParametersNotification object:nil];
        [center addObserver:self selector:@selector(quitting:) name:NSApplicationWillTerminateNotification object:nil];
    }
    return self;
}

- (void)addMenuItem
{
    NSMenu *menu = [NSApp windowsMenu];
    if (menu == nil) menu = [[[NSApp mainMenu] itemAtIndex:0] submenu];
    
    menuItem = [[NSMenuItem alloc] initWithTitle:(active ? L(@"Exit Studio Mode") : L(@"Studio Mode")) action:@selector(toggle:) keyEquivalent:@"f"];
    [menuItem setKeyEquivalentModifierMask:NSEventModifierFlagCommand | NSEventModifierFlagShift];
    [menuItem setTarget:self];
    
    NSInteger desk = [menu indexOfItemWithTitle:L(@"Mixing Desk")];
    if (desk >= 0) [menu insertItem:menuItem atIndex:desk + 1];
    else [menu addItem:menuItem];
}

#pragma mark Fenêtres

// Les vraies fenêtres de KSS-X : ni le fond, ni les panneaux, ni celles qui sont fermées ou dans le Dock
- (BOOL)isOurs:(NSWindow *)window
{
    if ([window isKindOfClass:[studioCover class]] || [window isKindOfClass:[NSPanel class]]) return NO;
    if (![window isVisible] || [window isMiniaturized]) return NO;
#ifdef __APPLE__
    if ([window isSheet] || ([window styleMask] & NSWindowStyleMaskFullScreen)) return NO;
#endif
    return ([window styleMask] & NSWindowStyleMaskTitled) != 0;
}

- (studioPlace *)placeOf:(NSWindow *)window
{
    for (studioPlace *place in places) if (place->window == window) return place;
    return nil;
}

- (studioPlace *)remember:(NSWindow *)window
{
    studioPlace *place = [self placeOf:window];
    if (place) return place;
    place = [[studioPlace alloc] init];
    place->window = window; // les fenêtres de KSS-X vivent aussi longtemps que l'application
    place->before = NSMakePoint(NSMinX([window frame]), NSMaxY([window frame]));
    [places addObject:place];
#if !__has_feature(objc_arc)
    [place release]; // le tableau le garde
#endif
    return place;
}

- (NSRect)areaOf:(NSScreen *)screen
{
    NSRect area = [screen frame];
#ifdef __APPLE__
    area.size.height -= [screen safeAreaInsets].top; // l'encoche des MacBook
#endif
    return NSInsetRect(area, kBorder, kBorder);
}

- (void)move:(NSArray *)moved
{
#ifdef __APPLE__
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        [context setDuration:kFade];
        for (studioPlace *place in moved) [[place->window animator] setFrame:place->frame display:YES];
    } completionHandler:nil];
#else
    for (studioPlace *place in moved) [place->window setFrame:place->frame display:YES];
#endif
}

// Range ensemble les fenêtres d'un même écran, au milieu. Chacune reste sur l'écran où elle était.
- (void)arrangeScreen:(NSScreen *)screen
{
    NSMutableArray *group = [NSMutableArray array];
    for (studioPlace *place in places)
    {
        NSScreen *its = [place->window screen] ? [place->window screen] : [[NSScreen screens] objectAtIndex:0];
        if ([self isOurs:place->window] && NSEqualRects([its frame], [screen frame]) && [group count] < 32) [group addObject:place];
    }
    if ([group count] == 0) return;
    
    // Le lecteur d'abord, donc à gauche ; ensuite, de la plus grande à la plus petite
    Class player = NSClassFromString(@"kssPlayer");
    [group sortUsingComparator:^NSComparisonResult(id a, id b) {
        NSWindow *wa = ((studioPlace *)a)->window, *wb = ((studioPlace *)b)->window;
        BOOL pa = player && [[wa windowController] isKindOfClass:player], pb = player && [[wb windowController] isKindOfClass:player];
        if (pa != pb) return pa ? NSOrderedAscending : NSOrderedDescending;
        CGFloat sa = [wa frame].size.width * [wa frame].size.height, sb = [wb frame].size.width * [wb frame].size.height;
        return sa > sb ? NSOrderedAscending : sa < sb ? NSOrderedDescending : NSOrderedSame;
    }];
    
    NSRect area = [self areaOf:screen], frames[32], all = NSZeroRect;
    int count = 0;
    for (studioPlace *place in group)
    {
        frames[count] = bestPlace([place->window frame].size, frames, count, area);
        all = count ? NSUnionRect(all, frames[count]) : frames[count];
        count++;
    }
    CGFloat dx = round(NSMidX(area) - NSMidX(all)), dy = round(NSMidY(area) - NSMidY(all));
    for (int i = 0; i < count; i++) ((studioPlace *)[group objectAtIndex:i])->frame = NSOffsetRect(frames[i], dx, dy);
    [self move:group];
}

- (void)windowShown:(NSNotification *)notification
{
    if (!active) return;
    // Au tour suivant : la fenêtre a fini de s'installer
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(placeNewWindows) object:nil];
    [self performSelector:@selector(placeNewWindows) withObject:nil afterDelay:0];
}

// Une fenêtre ouverte dans le studio : on lui cherche une place libre, sans bouger les autres
- (void)placeNewWindows
{
    if (!active) return;
    for (NSWindow *window in [NSArray arrayWithArray:[NSApp windows]])
    {
        if (![self isOurs:window] || [self placeOf:window]) continue;
        NSScreen *screen = [window screen] ? [window screen] : [[NSScreen screens] objectAtIndex:0];
        NSRect others[32];
        int count = 0;
        for (studioPlace *place in places)
            if ([self isOurs:place->window] && NSIntersectsRect([place->window frame], [screen frame]) && count < 32) others[count++] = [place->window frame];
        
        studioPlace *place = [self remember:window];
        place->frame = bestPlace([window frame].size, others, count, [self areaOf:screen]);
        [self move:[NSArray arrayWithObject:place]];
    }
}

#pragma mark Fond

- (void)openCovers
{
    for (NSScreen *screen in [NSScreen screens])
    {
        studioCover *cover = [[studioCover alloc] initWithContentRect:[screen frame] styleMask:NSWindowStyleMaskBorderless
                                                              backing:NSBackingStoreBuffered defer:NO];
        studioCoverView *view = [[studioCoverView alloc] initWithFrame:NSMakeRect(0, 0, [screen frame].size.width, [screen frame].size.height)];
        [cover setReleasedWhenClosed:NO];
        [cover setContentView:view];
        [cover setHasShadow:NO];
        [cover setExcludedFromWindowsMenu:YES];
#ifdef __APPLE__
        [cover setAnimationBehavior:NSWindowAnimationBehaviorNone];
        [cover setCollectionBehavior:NSWindowCollectionBehaviorIgnoresCycle | NSWindowCollectionBehaviorFullScreenNone];
#endif
        [cover setFrame:[screen frame] display:NO];
        [covers addObject:cover];
#if !__has_feature(objc_arc)
        [view release];
        [cover release]; // le tableau le garde
#endif
    }
}

- (void)closeCovers
{
    for (NSWindow *cover in covers) [cover orderOut:nil];
    [covers removeAllObjects];
}

// Le fond devant les autres applications, et nos fenêtres devant le fond, dans l'ordre où elles étaient
- (void)raise
{
    NSArray *order = [NSArray arrayWithArray:[NSApp orderedWindows]]; // de l'avant vers l'arrière
    for (NSWindow *cover in covers) [cover orderFront:nil];
    for (NSWindow *window in [order reverseObjectEnumerator]) if ([self isOurs:window]) [window orderFront:nil];
}

- (void)cameBack:(NSNotification *)notification
{
    if (active) [self raise];
}

- (void)screensChanged:(NSNotification *)notification
{
    if (!active) return;
    [self closeCovers];
    [self openCovers];
    [self raise];
    for (NSScreen *screen in [NSScreen screens]) [self arrangeScreen:screen];
}

#pragma mark Entrer et sortir

- (void)enter
{
    active = YES;
    [self openCovers];
    for (NSWindow *window in [NSArray arrayWithArray:[NSApp windows]]) if ([self isOurs:window]) [self remember:window];
    
#ifdef __APPLE__
    // Le menu et le Dock reviennent quand la souris touche le bord de l'écran
    [NSApp setPresentationOptions:NSApplicationPresentationAutoHideMenuBar | NSApplicationPresentationAutoHideDock];
    for (NSWindow *cover in covers) [cover setAlphaValue:0];
    [self raise];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        [context setDuration:kFade];
        for (NSWindow *cover in covers) [[cover animator] setAlphaValue:1];
    } completionHandler:nil];
    
    // Échap sort, sauf dans un panneau, une alerte ou un champ de texte
    escapeMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
        NSWindow *window = [event window];
        if ([event keyCode] != 53 || [NSApp modalWindow] || [window attachedSheet] || [window isKindOfClass:[NSPanel class]]
            || [[window firstResponder] isKindOfClass:[NSText class]]) return event;
        [self performSelector:@selector(toggle:) withObject:nil afterDelay:0];
        return nil;
    }];
#if !__has_feature(objc_arc)
    [escapeMonitor retain];
#endif
#else
    [self raise];
#endif
    for (NSScreen *screen in [NSScreen screens]) [self arrangeScreen:screen];
}

// Chaque fenêtre retrouve sa place d'avant
- (void)leave:(BOOL)animated
{
    active = NO;
    for (studioPlace *place in places)
    {
        NSRect frame = [place->window frame];
        frame.origin = NSMakePoint(place->before.x, place->before.y - frame.size.height);
        place->frame = frame;
    }
    if (animated) [self move:places];
    else for (studioPlace *place in places) [place->window setFrame:place->frame display:NO];
    [places removeAllObjects];
    
#ifdef __APPLE__
    if (escapeMonitor) [NSEvent removeMonitor:escapeMonitor];
#if !__has_feature(objc_arc)
    [escapeMonitor release];
#endif
    escapeMonitor = nil;
    [NSApp setPresentationOptions:NSApplicationPresentationDefault];
    
    if (animated)
    {
        NSArray *fading = [NSArray arrayWithArray:covers];
        [covers removeAllObjects];
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
            [context setDuration:kFade];
            for (NSWindow *cover in fading) [[cover animator] setAlphaValue:0];
        } completionHandler:^{
            for (NSWindow *cover in fading) [cover orderOut:nil];
        }];
    }
#endif
    [self closeCovers];
}

- (void)toggle:(id)sender
{
    if (active) [self leave:YES]; else [self enter];
    [menuItem setTitle:(active ? L(@"Exit Studio Mode") : L(@"Studio Mode"))];
}

// Sinon, les positions du studio seraient enregistrées à la place des vraies
- (void)quitting:(NSNotification *)notification
{
    if (active) [self leave:NO];
}

@end
