#import "pluginWindow.h"
#import "localized.h"

static const CGFloat kLeastW = 260, kNoteW = 420, kNoteH = 80, kMostH = 760;

@interface pluginBack : NSView
{
    @public
    NSString *text; // non retenu
}
@end

@implementation pluginBack

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }

- (void)drawRect:(NSRect)dirty
{
    [[NSColor colorWithCalibratedRed:0x15 / 255.0 green:0x18 / 255.0 blue:0x1c / 255.0 alpha:1] set];
    NSRectFill([self bounds]);
    if (text == nil) return;
    NSMutableParagraphStyle *paragraph = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [paragraph setAlignment:NSTextAlignmentCenter];
    [text drawInRect:NSInsetRect([self bounds], 20, 24)
      withAttributes:[NSDictionary dictionaryWithObjectsAndKeys:[NSFont systemFontOfSize:12], NSFontAttributeName, paragraph, NSParagraphStyleAttributeName,
                      [NSColor colorWithCalibratedWhite:0.6 alpha:1], NSForegroundColorAttributeName, nil]];
}

@end

// ---------------------------------------------------------------------------
// Les vues des Audio Units
// ---------------------------------------------------------------------------
@interface NSObject (AudioUnitViews)
- (NSView *)uiViewForAudioUnit:(AudioUnit)unit withSize:(NSSize)size;
- (id)initWithAudioUnit:(AudioUnit)unit displayFlags:(UInt32)flags;
@end

#ifdef __APPLE__
static NSView *ownView(AudioUnit unit) // celle de l'éditeur
{
    UInt32 size = 0;
    Boolean writable;
    if (AudioUnitGetPropertyInfo(unit, kAudioUnitProperty_CocoaUI, kAudioUnitScope_Global, 0, &size, &writable) != noErr || size < sizeof(AudioUnitCocoaViewInfo)) return nil;
    AudioUnitCocoaViewInfo *info = calloc(1, size);
    if (info == NULL) return nil;
    NSView *view = nil;
    if (AudioUnitGetProperty(unit, kAudioUnitProperty_CocoaUI, kAudioUnitScope_Global, 0, info, &size) == noErr)
    {
        NSBundle *bundle = [NSBundle bundleWithURL:(__bridge NSURL *)info->mCocoaAUViewBundleLocation];
        Class maker = [bundle classNamed:(__bridge NSString *)info->mCocoaAUViewClass[0]];
        id factory = [[[maker alloc] init] autorelease];
        if ([factory respondsToSelector:@selector(uiViewForAudioUnit:withSize:)]) view = [factory uiViewForAudioUnit:unit withSize:NSMakeSize(640, 400)];
        int classes = (int)((size - sizeof(CFURLRef)) / sizeof(CFStringRef));
        for (int i = 0; i < classes; i++) if (info->mCocoaAUViewClass[i]) CFRelease(info->mCocoaAUViewClass[i]);
        if (info->mCocoaAUViewBundleLocation) CFRelease(info->mCocoaAUViewBundleLocation);
    }
    free(info);
    return view;
}

static NSView *plainView(AudioUnit unit) // celle d'Apple : un curseur par réglage
{
    Class generic = NSClassFromString(@"AUGenericView");
    if (generic == nil)
    {
        [[NSBundle bundleWithPath:@"/System/Library/Frameworks/CoreAudioKit.framework"] load];
        generic = NSClassFromString(@"AUGenericView");
    }
    NSView *view = [[[generic alloc] initWithAudioUnit:unit displayFlags:4] autorelease]; // 4 : les réglages, sans titre
    if (view == nil || NSHeight([view frame]) <= kMostH) return view;
    
    // Trop haute pour l'écran : elle défile
    NSScrollView *scroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth([view frame]) + 16, kMostH)] autorelease];
    [scroll setHasVerticalScroller:YES];
    [scroll setDocumentView:view];
    [view scrollPoint:NSMakePoint(0, [view isFlipped] ? 0 : NSHeight([view frame]))];
    return scroll;
}
#else
extern NSView *ownView(AudioUnit unit), *plainView(AudioUnit unit); // le banc d'essai donne les siennes
#endif

// ---------------------------------------------------------------------------
@implementation pluginWindow

- (id)initWithVst:(VSTHOST *)host unit:(AudioUnit)audioUnit title:(NSString *)title key:(NSString *)key
{
    NSWindow *window = [[[NSWindow alloc] initWithContentRect:NSMakeRect(300, 300, kNoteW, kNoteH)
                                                    styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
                                                      backing:NSBackingStoreBuffered
                                                        defer:YES] autorelease];
    self = [super initWithWindow:window];
    if (self)
    {
        vst = host;
        unit = audioUnit;
        [self setShouldCascadeWindows:NO];
        [window setTitle:title];
        [window setReleasedWhenClosed:NO];
        [window setContentView:[[[pluginBack alloc] initWithFrame:NSMakeRect(0, 0, kNoteW, kNoteH)] autorelease]];
        [window setDelegate:self];
#ifdef __APPLE__
        [window setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]];
#endif
        [window center];
        [window setFrameAutosaveName:key];
    }
    return self;
}

- (void)dealloc
{
    [self shut];
    [note release];
    [super dealloc];
}

- (void)showWindow:(id)sender
{
    [self openStage];
    [super showWindow:sender];
}

- (void)windowWillClose:(NSNotification *)notification { [self closeStage]; }

- (void)shut
{
    if (vst == NULL && unit == NULL) return;
    if ([[self window] isVisible]) [[self window] close];
    [self closeStage];
    [[self window] setDelegate:nil];
    vst = NULL;
    unit = NULL;
}

#pragma mark Tailles

- (BOOL)resizes
{
    if (plugin.width <= 0) return NO;
    if (vst) return VST_view_resizes(vst) != 0;
    return ([unitView autoresizingMask] & (NSViewWidthSizable | NSViewHeightSizable)) == (NSViewWidthSizable | NSViewHeightSizable);
}

- (void)fit:(int *)width height:(int *)height
{
    if (vst) VST_fit_view(vst, width, height);
}

- (void)say:(NSString *)text
{
    NSString *copy = [text copy];
    [note release];
    note = copy;
}

// La fenêtre à la taille du plugin, sans bouger son coin en haut à gauche
- (void)layout
{
    NSWindow *window = [self window];
    pluginBack *back = [window contentView];
    back->text = plugin.width > 0 ? nil : note;
#ifdef __APPLE__
    // Les coins ne se tirent que si le plugin sait changer de taille
    NSUInteger mask = [window styleMask] & ~(NSUInteger)NSWindowStyleMaskResizable;
    if ([self resizes]) mask |= NSWindowStyleMaskResizable;
    if (mask != [window styleMask]) [window setStyleMask:mask];
#endif
    NSSize size = plugin.width > 0 ? NSMakeSize(MAX(kLeastW, plugin.width), plugin.height) : NSMakeSize(kNoteW, kNoteH);
    if (!NSEqualSizes(size, [back frame].size))
    {
        NSRect frame = [window frame], fresh = [window frameRectForContentRect:NSMakeRect(0, 0, size.width, size.height)];
        fresh.origin = NSMakePoint(NSMinX(frame), NSMaxY(frame) - fresh.size.height);
        BOOL before = sizing;
        sizing = YES;
        [window setFrame:fresh display:NO];
        sizing = before;
    }
    [self placeStage];
    [back setNeedsDisplay:YES];
}

- (void)placeStage // au milieu, si le plugin est plus étroit que sa fenêtre
{
    [stage setFrame:NSMakeRect(floor((NSWidth([[[self window] contentView] bounds]) - plugin.width) / 2), 0, plugin.width, plugin.height)];
}

- (NSSize)windowWillResize:(NSWindow *)window toSize:(NSSize)size
{
    if (plugin.width <= 0) return size;
    NSRect content = [window contentRectForFrameRect:NSMakeRect(0, 0, size.width, size.height)];
    int width = MAX(1, (int)content.size.width), height = MAX(1, (int)content.size.height);
    [self fit:&width height:&height];
    return [window frameRectForContentRect:NSMakeRect(0, 0, MAX(kLeastW, width), height)].size;
}

- (void)windowDidResize:(NSNotification *)notification
{
    if (sizing || plugin.width <= 0) return;
    NSRect bounds = [[[self window] contentView] bounds];
    int width = (int)NSWidth(bounds), height = (int)NSHeight(bounds);
    if (width < 1 || height < 1) return;
    [self fit:&width height:&height];
    if (width == (int)plugin.width && height == (int)plugin.height) return;
    plugin = NSMakeSize(width, height);
    sizing = YES;
    [self placeStage];
    if (vst) VST_size_view(vst, width, height);
    else [unitView setFrame:NSMakeRect(0, 0, width, height)];
    sizing = NO;
    [[[self window] contentView] setNeedsDisplay:YES];
}

// Le plugin veut une autre taille
static void pluginResized(void *context, int width, int height)
{
    pluginWindow *me = (__bridge pluginWindow *)context;
    if (width < 1 || height < 1 || width > 8000 || height > 8000) return;
    me->plugin = NSMakeSize(width, height);
    [me layout];
}

- (void)unitViewResized:(NSNotification *)notification
{
    if (sizing) return;
    NSSize size = [unitView frame].size;
    if (size.width >= 1 && size.height >= 1 && !NSEqualSizes(size, plugin)) pluginResized((__bridge void *)self, (int)ceil(size.width), (int)ceil(size.height));
}

#pragma mark Ouvrir et fermer

- (void)placeUnitView:(NSView *)view
{
    if (view == nil)
    {
        [self say:L(@"This plugin has no window of its own. It works all the same.")];
        [self layout];
        return;
    }
    unitView = [view retain];
    plugin = NSMakeSize(MAX(1, ceil(NSWidth([view frame]))), MAX(1, ceil(NSHeight([view frame]))));
    sizing = YES;
    [self layout];
    [view setFrame:NSMakeRect(0, 0, plugin.width, plugin.height)];
    [stage addSubview:view];
    [stage setAutoresizesSubviews:NO];
    sizing = NO;
    [view setPostsFrameChangedNotifications:YES];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(unitViewResized:) name:NSViewFrameDidChangeNotification object:view];
}

- (NSView *)anyView { return ownView(unit) ?: plainView(unit); }

- (void)openUnit
{
#ifdef __APPLE__
    // Une Audio Unit récente (version 3) donne sa vue plus tard, sur demande
    AudioComponentDescription found;
    AudioComponent component = AudioComponentInstanceGetComponent(unit);
    if (AudioComponentGetDescription(component, &found) == noErr && (found.componentFlags & kAudioComponentFlag_IsV3AudioUnit))
    {
        void (^arrived)(NSViewController *) = [[^(NSViewController *made) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (unit == NULL || stage == nil || unitView) return; // la fenêtre a été refermée entre-temps
                controller = [made retain];
                NSView *view = [made view];
                NSSize size = [made preferredContentSize];
                if (view && size.width > 0 && size.height > 0) [view setFrameSize:size];
                [self placeUnitView:view ?: [self anyView]];
            });
        } copy] autorelease];
        if (AudioUnitSetProperty(unit, kAudioUnitProperty_RequestViewController, kAudioUnitScope_Global, 0, &arrived, sizeof(arrived)) == noErr) return;
    }
#endif
    [self placeUnitView:[self anyView]];
}

- (void)openStage
{
    if (stage || (vst == NULL && unit == NULL)) return;
    [self say:vst ? L(@"This plugin has no window of its own. It works all the same.") : nil]; // une Audio Unit peut répondre plus tard
    stage = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 1, 1)];
    [[[self window] contentView] addSubview:stage];
    if (unit) { [self openUnit]; if (plugin.width <= 0) [self layout]; return; }
    
    int width = 0, height = 0;
    BOOL before = sizing;
    sizing = YES;
    BOOL opened = VST_open_view(vst, (__bridge void *)stage, pluginResized, (__bridge void *)self, &width, &height);
    sizing = before;
    if (opened) plugin = NSMakeSize(width, height);
    else [self closeStage];
    [self layout];
}

- (void)closeStage
{
    if (vst) VST_close_view(vst);
    if (unitView)
    {
        [[NSNotificationCenter defaultCenter] removeObserver:self name:NSViewFrameDidChangeNotification object:unitView];
        [unitView removeFromSuperview];
        [unitView release];
        unitView = nil;
    }
    [controller release];
    controller = nil;
    [stage removeFromSuperview];
    [stage release];
    stage = nil;
    plugin = NSZeroSize;
}

@end
