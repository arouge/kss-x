//
//  equalizer.m
//  KSS-X
//
//  Created by Valken on 19.03.2026.
//

#import "equalizer.h"

// Les méthodes de mainMenu utilisées ici ; elles n'attendent qu'un objet qui répond à floatValue ou intValue
@interface NSObject (equalizerCoordinator)
- (void)volumeChange:(id)volume;
- (void)setEqualizerGain:(id)gain forBand:(int)band;
- (void)setEqualizerEnabled:(id)status;
- (void)setReverbWetness:(id)wetness;
@end

// ---------------------------------------------------------------------------
// Les onze curseurs
// ---------------------------------------------------------------------------
enum { kEqFaders = 9, kReverb = 9, kVolume = 10, kFaders = 11 };

// L'égaliseur d'Apple a 31 bandes ; chaque curseur en règle quelques-unes
static const struct { int first, last; const char *range; } kBands[kEqFaders] = {
    {  0,  3, "20-40"    }, {  4,  7, "50-100"   }, {  8, 10, "125-200"   },
    { 11, 13, "250-400"  }, { 14, 17, "500-1k"   }, { 18, 20, "1.2-2k"    },
    { 21, 24, "2.5-5k"   }, { 25, 28, "6.3-12k"  }, { 29, 30, "16-20k"    }
};

static NSString *keyOfFader(int fader)
{
    if (fader == kReverb) return @"reverbWetness";
    if (fader == kVolume) return @"MainVolume";
    return [NSString stringWithFormat:@"EQ_Slider_%d", fader];
}

// ---------------------------------------------------------------------------
// Couleurs et géométrie, comme la table de mixage (la vue est retournée : y descend)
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

static void drawCentered(NSString *text, CGFloat x, CGFloat y, CGFloat size, BOOL bold, int color)
{
    NSDictionary *style = [NSDictionary dictionaryWithObjectsAndKeys:
                           bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size], NSFontAttributeName,
                           rgb(color, 1), NSForegroundColorAttributeName, nil];
    NSSize s = [text sizeWithAttributes:style];
    [text drawAtPoint:NSMakePoint(round(x - s.width / 2), round(y - s.height / 2)) withAttributes:style];
}

static const CGFloat kMargin = 14, kStrip = 60, kPad = 12, kGap = 12;
static const CGFloat kEqX = 14, kEqW = 9 * 60 + 24, kOutX = 14 + 9 * 60 + 24 + 12, kOutW = 2 * 66 + 24;
static const CGFloat kViewW = 14 + 9 * 60 + 24 + 12 + 2 * 66 + 24 + 14, kViewH = 366;
static const CGFloat kFaderY = 92, kFaderH = 200, kValueY = 318, kNameY = 336;

// ---------------------------------------------------------------------------
@interface equalizerView : NSView
{
    equalizer *owner;       // non retenu : il contient la vue
    float values[kFaders];  // dB, puis 0 à 100 pour la réverbération, 0 à 1 pour le volume
    float gainRange;        // l'égaliseur va de -gainRange à +gainRange
    BOOL  bypass;
    int   dragged;          // -1 : aucun
    float dragValue;
    CGFloat dragY;
}
- (id)initWithOwner:(equalizer *)anOwner;
@end

@implementation equalizerView

- (id)initWithOwner:(equalizer *)anOwner
{
    self = [super initWithFrame:NSMakeRect(0, 0, kViewW, kViewH)];
    if (self)
    {
        owner = anOwner;
        dragged = -1;
        gainRange = 12;
        
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        for (int i = 0; i < kFaders; i++)
        {
            if ([defaults objectForKey:keyOfFader(i)]) values[i] = [defaults floatForKey:keyOfFader(i)];
            else values[i] = i == kVolume ? 1 : 0;
            if (i < kEqFaders && fabsf(values[i]) > 12.01f) gainRange = 20; // le maximum de l'égaliseur d'Apple
        }
        bypass = [defaults boolForKey:@"EQ_Bypass"];
        
        // Le moteur part des mêmes réglages que l'écran
        for (int i = 0; i < kFaders; i++) [owner applyFader:i value:values[i]];
        [owner applyBypass:bypass];
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

#pragma mark Correspondances

- (CGFloat)centerOf:(int)fader
{
    if (fader < kEqFaders) return kEqX + kPad + kStrip * (fader + 0.5);
    return kOutX + kPad + 66 * (fader - kEqFaders + 0.5);
}

- (float)lowestOf:(int)fader  { return fader < kEqFaders ? -gainRange : 0; }
- (float)highestOf:(int)fader { return fader < kEqFaders ? gainRange : fader == kReverb ? 100 : 1; }

- (CGFloat)yOf:(int)fader value:(float)value
{
    float low = [self lowestOf:fader], high = [self highestOf:fader];
    value = value < low ? low : value > high ? high : value;
    return kFaderY + kFaderH * (high - value) / (high - low);
}

- (NSRect)bypassRect { return NSMakeRect(kEqX + kEqW - 12 - 66, kMargin + 9, 66, 22); }

- (int)faderAt:(NSPoint)p
{
    if (p.y < kFaderY - 12 || p.y > kFaderY + kFaderH + 12) return -1;
    for (int i = 0; i < kFaders; i++)
        if (fabs(p.x - [self centerOf:i]) <= 22) return i;
    return -1;
}

#pragma mark Souris

- (void)setValue:(float)value fader:(int)fader
{
    float low = [self lowestOf:fader], high = [self highestOf:fader];
    value = value < low ? low : value > high ? high : value;
    if (fader < kEqFaders && fabsf(value) < gainRange * 0.02f) value = 0; // 0 dB est facile à retrouver
    if (value == values[fader]) return;
    values[fader] = value;
    [owner applyFader:fader value:value];
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    dragged = -1;
    
    if (NSPointInRect(p, [self bypassRect]))
    {
        bypass = !bypass;
        [owner applyBypass:bypass];
        [self setNeedsDisplay:YES];
        return;
    }
    
    int fader = [self faderAt:p];
    if (fader < 0 || (fader < kEqFaders && bypass)) return; // égaliseur contourné : ses curseurs sont bloqués
    
    // Double-clic : retour à zéro. Pas pour le volume, qui remonterait d'un coup.
    if ([event clickCount] == 2 && fader != kVolume)
    {
        [self setValue:0 fader:fader];
        return;
    }
    dragged = fader;
    dragValue = values[fader];
    dragY = p.y;
}

- (void)mouseDragged:(NSEvent *)event
{
    if (dragged < 0) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    float span = [self highestOf:dragged] - [self lowestOf:dragged];
    [self setValue:dragValue + (dragY - p.y) / kFaderH * span fader:dragged];
}

- (void)mouseUp:(NSEvent *)event
{
    dragged = -1;
}

#pragma mark Dessin

// La courbe passe par les neuf boutons et se remplit à partir de 0 dB
- (void)drawCurve
{
    int color = bypass ? 0x7b838e : 0x4fb7ff;
    CGFloat left = kEqX + kPad, right = left + kStrip * kEqFaders, zero = [self yOf:0 value:0];
    NSBezierPath *line = [NSBezierPath bezierPath];
    
    NSPoint from = NSMakePoint(left, [self yOf:0 value:values[0]]);
    [line moveToPoint:from];
    for (int i = 0; i <= kEqFaders; i++)
    {
        int f = i < kEqFaders ? i : kEqFaders - 1;
        NSPoint to = NSMakePoint(i < kEqFaders ? [self centerOf:i] : right, [self yOf:f value:values[f]]);
        CGFloat half = (to.x - from.x) / 2;
        [line curveToPoint:to controlPoint1:NSMakePoint(from.x + half, from.y) controlPoint2:NSMakePoint(to.x - half, to.y)];
        from = to;
    }
    
    NSBezierPath *area = [[line copy] autorelease];
    [area lineToPoint:NSMakePoint(right, zero)];
    [area lineToPoint:NSMakePoint(left, zero)];
    [area closePath];
    [rgb(color, 0.16) set];
    [area fill];
    [rgb(color, 0.9) set];
    [line setLineWidth:1.5];
    [line stroke];
}

- (void)drawFader:(int)fader
{
    CGFloat x = [self centerOf:fader], y = [self yOf:fader value:values[fader]];
    BOOL eq = fader < kEqFaders, off = eq && bypass;
    
    fillRound(NSMakeRect(x - 2.5, kFaderY - 4, 5, kFaderH + 8), 2, rgb(0x0d0f12, 1));
    if (!eq) // jauge depuis le bas
        fillRound(NSMakeRect(x - 1.5, y, 3, kFaderY + kFaderH + 2 - y), 1.5, rgb(fader == kReverb ? 0x5fe0d0 : 0x3ddc84, 1));
    
    fillRound(NSMakeRect(x - 13, y - 9, 26, 19), 3, rgb(0x0d0f12, 1));
    fillRound(NSMakeRect(x - 12, y - 8, 24, 16), 2.5, rgb(off ? 0x7b838e : 0xd6dae0, 1));
    [rgb(0x15181c, 1) set];
    NSRectFill(NSMakeRect(x - 12, y - 0.75, 24, 1.5));
    
    NSString *value, *name;
    if (eq)
    {
        value = fabsf(values[fader]) < 0.05f ? @"0.0 dB" : [NSString stringWithFormat:@"%+.1f dB", values[fader]];
        name = [NSString stringWithUTF8String:kBands[fader].range];
    }
    else
    {
        value = [NSString stringWithFormat:@"%.0f %%", values[fader] * (fader == kReverb ? 1 : 100)];
        name = fader == kReverb ? @"dry / wet" : @"master";
    }
    drawCentered(value, x, kValueY, 10, NO, off ? 0x8d95a0 : 0xf2f4f7);
    drawCentered(name, x, kNameY, 10, NO, 0x8d95a0);
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    CGFloat panelH = kViewH - kMargin * 2;
    [rgb(0x15181c, 1) set];
    NSRectFill(b);
    fillRound(NSMakeRect(kEqX, kMargin, kEqW, panelH), 8, rgb(0x23272d, 1));
    fillRound(NSMakeRect(kOutX, kMargin, kOutW, panelH), 8, rgb(0x23272d, 1));
    
    NSDictionary *style = [NSDictionary dictionaryWithObjectsAndKeys:[NSFont boldSystemFontOfSize:13], NSFontAttributeName,
                           rgb(0xf2f4f7, 1), NSForegroundColorAttributeName, nil];
    [@"Equalizer" drawAtPoint:NSMakePoint(kEqX + 13, kMargin + 11) withAttributes:style];
    
    NSRect button = [self bypassRect];
    fillRound(button, 5, rgb(0x0d0f12, 1));
    fillRound(NSInsetRect(button, 1, 1), 4, rgb(bypass ? 0xffc83d : 0x31363e, 1));
    drawCentered(@"BYPASS", NSMidX(button), NSMidY(button), 10, YES, bypass ? 0x101214 : 0xa9b0ba);
    
    // Low, Medium, High : trois curseurs chacun
    static NSString *names[3] = { @"Low", @"Medium", @"High" };
    for (int g = 0; g < 3; g++)
    {
        drawCentered(names[g], [self centerOf:g * 3 + 1], 68, 11, YES, bypass ? 0x8d95a0 : 0xf2f4f7);
        if (g == 0) continue;
        [rgb(0x15181c, 1) set];
        NSRectFill(NSMakeRect(kEqX + kPad + kStrip * 3 * g, 62, 1, kViewH - kMargin - 12 - 62));
    }
    drawCentered(@"Reverb", [self centerOf:kReverb], 68, 11, YES, 0xf2f4f7);
    drawCentered(@"Volume", [self centerOf:kVolume], 68, 11, YES, 0xf2f4f7);
    [rgb(0x15181c, 1) set];
    NSRectFill(NSMakeRect(kOutX + kOutW / 2, 62, 1, kViewH - kMargin - 12 - 62));
    
    // Graduations
    for (int m = -2; m <= 2; m++)
    {
        CGFloat y = round([self yOf:0 value:m * gainRange / 2]);
        [rgb(m == 0 ? 0x5a626e : 0x343a43, 1) set];
        NSRectFill(NSMakeRect(kEqX + kPad, y, kStrip * kEqFaders, 1));
    }
    [rgb(0x5a626e, 1) set];
    for (int f = kReverb; f <= kVolume; f++)
        for (int m = 0; m <= 4; m++)
            NSRectFill(NSMakeRect([self centerOf:f] - 11, round(kFaderY + kFaderH * m / 4), 22, 1));
    
    [self drawCurve];
    for (int i = 0; i < kFaders; i++) [self drawFader:i];
}

@end

// ---------------------------------------------------------------------------
@implementation equalizer

- (instancetype)initWithWindowNibName:(NSString *)nibName coordinator:(id)coordinator
{
    NSWindow *window = [[[NSWindow alloc] initWithContentRect:NSMakeRect(200, 200, kViewW, kViewH)
                                                    styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
                                                      backing:NSBackingStoreBuffered
                                                        defer:YES] autorelease];
    self = [super initWithWindow:window];
    if (self)
    {
        self.coordinator = coordinator;
        [self setShouldCascadeWindows:NO];
        
        view = [[[equalizerView alloc] initWithOwner:self] autorelease]; // applique les réglages enregistrés
        [window setTitle:@"Effects"];
        [window setReleasedWhenClosed:NO];
        [window setContentView:view];
        [window setBackgroundColor:rgb(0x15181c, 1)];
#ifdef __APPLE__
        [window setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]];
        [window setTitlebarAppearsTransparent:YES];
#endif
        [window center];
        [window setFrameAutosaveName:@"effectsWindow"];
    }
    return self;
}

- (void)applyFader:(int)fader value:(float)value
{
    NSNumber *number = [NSNumber numberWithFloat:value];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    
    // Inutile d'enregistrer ce qu'on vient de relire
    if (view) [defaults setFloat:value forKey:keyOfFader(fader)];
    
    if (fader == kReverb)      [_coordinator setReverbWetness:number];
    else if (fader == kVolume) [_coordinator volumeChange:number];
    else
        for (int band = kBands[fader].first; band <= kBands[fader].last; band++)
            [_coordinator setEqualizerGain:number forBand:band];
}

- (void)applyBypass:(BOOL)bypass
{
    if (view) [[NSUserDefaults standardUserDefaults] setBool:bypass forKey:@"EQ_Bypass"];
    
    // Malgré son nom, le moteur attend 1 pour contourner l'égaliseur
    [_coordinator setEqualizerEnabled:[NSNumber numberWithInt:bypass ? 1 : 0]];
}

@end
