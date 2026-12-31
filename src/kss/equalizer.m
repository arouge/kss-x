//
//  equalizer.m
//  KSS-X
//
//  Created by Valken on 19.03.2026.
//

#import "equalizer.h"
#import "soundSpectrum.h"
#import "vstRack.h"
#import "darkAlert.h"
#import "localized.h"
#include <math.h>

// Les méthodes de mainMenu utilisées ici
@interface NSObject (equalizerCoordinator)
- (void)volumeChange:(id)volume;
- (void)setEqualizerPoints:(const EqPoint *)points count:(int)count;
- (void)setEqualizerEnabled:(id)status;
- (void)setReverbWetness:(id)wetness;
@end

// ---------------------------------------------------------------------------
// Couleurs et outils, comme la table de mixage (la vue est retournée : y descend)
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

// side : 0 à gauche de x, 0.5 centré, 1 à droite
static void drawText(NSString *text, CGFloat x, CGFloat y, CGFloat side, CGFloat size, BOOL bold, int color)
{
    NSDictionary *style = textStyle(size, bold, color);
    NSSize s = [text sizeWithAttributes:style];
    [text drawAtPoint:NSMakePoint(round(x - s.width * side), round(y - s.height / 2)) withAttributes:style];
}

static void drawButton(NSString *title, NSRect rect, int face, int text)
{
    fillRound(rect, 5, rgb(0x0d0f12, 1));
    fillRound(NSInsetRect(rect, 1, 1), 4, rgb(face, 1));
    drawText(title, NSMidX(rect), NSMidY(rect), 0.5, 10, YES, text);
}

// ---------------------------------------------------------------------------
// Géométrie
// ---------------------------------------------------------------------------
enum { kGraphW = 780, kGraphH = 288, kColumns = kGraphW / 2 + 1, kSpectrum = 196 };
enum { FaderReverb, FaderVolume, FaderCount };

static const CGFloat kPanelY = 14, kEqX = 14, kEqW = kGraphW + 52, kGraphX = 14 + 38, kGraphY = 52;
static const CGFloat kStripY = 52 + kGraphH + 28, kOutX = 14 + kGraphW + 52 + 12, kOutW = 156;
static const CGFloat kViewW = 14 + kGraphW + 52 + 12 + 156 + 14, kViewH = 52 + kGraphH + 28 + 22 + 12 + 14;
static const CGFloat kFaderY = 92, kFaderH = 246;

static const float kLowest = 20, kHighest = 20000, kRange = 24; // Hz, Hz, dB
static const CGFloat kReach = 12;   // distance à laquelle on attrape un point
static const float kFall = 0.96f;   // chute du spectre, en hauteurs d'image par seconde

static NSString * const kTypeNames[EqTypeCount] = { @"BELL", @"LOW SHELF", @"HIGH SHELF", @"LOW CUT", @"HIGH CUT", @"NOTCH" };
static const int kPalette[8] = { 0xff9f43, 0x3ddc84, 0xff6b81, 0xffc83d, 0xa78bfa, 0x5fe0d0, 0xff8fd0, 0xb6e34b };

static CGFloat xOfFreq(float freq)
{
    return kGraphX + kGraphW * log(freq / kLowest) / log(kHighest / kLowest);
}

static float freqOfX(CGFloat x)
{
    return kLowest * pow(kHighest / kLowest, (x - kGraphX) / kGraphW);
}

static CGFloat yOfGain(float gain)
{
    return kGraphY + kGraphH * (kRange - gain) / (2 * kRange);
}

static float gainOfY(CGFloat y)
{
    return kRange - (y - kGraphY) / kGraphH * 2 * kRange;
}

static float within(float value, float low, float high)
{
    return value < low ? low : value > high ? high : value;
}

static NSRect graphRect(void) { return NSMakeRect(kGraphX, kGraphY, kGraphW, kGraphH); }

// ---------------------------------------------------------------------------
@interface equalizerView : NSView
{
    equalizer *owner;            // non retenu : il contient la vue
    
    EqPoint points[kEqMaxPoints];
    int     colors[kEqMaxPoints]; // chaque point garde sa couleur, même si un autre disparaît
    int     count, selected;      // selected : -1, aucun
    NSString *fileName;           // le dernier réglage ouvert ou enregistré : le nom proposé par SAVE
    EqPoint removed[kEqMaxPoints]; // ce que CLEAR a enlevé, pour UNDO
    int     removedCount;
    BOOL    bypass;
    
    float   faders[FaderCount];  // réverbération de 0 à 100, volume de 0 à 1
    
    int     draggedFader;        // -1 : aucun
    BOOL    draggingPoint, draggingWidth;
    NSPoint grabbed;             // la souris au début du geste
    EqPoint grabbedPoint;
    float   grabbedValue;
    
    float   curves[kEqMaxPoints][kColumns], total[kColumns]; // dB, tous les deux pixels
    float   heights[kSpectrum];
    NSTimeInterval updated;
}
- (id)initWithOwner:(equalizer *)anOwner;
- (void)refreshSpectrum;
- (void)toggleBypass;
@end

@implementation equalizerView

- (id)initWithOwner:(equalizer *)anOwner
{
    self = [super initWithFrame:NSMakeRect(0, 0, kViewW, kViewH)];
    if (self)
    {
        owner = anOwner;
        selected = draggedFader = -1;
        
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        count = eqLoad(points);
        for (int i = 0; i < count; i++) colors[i] = i % 8;
        faders[FaderReverb] = [defaults floatForKey:@"reverbWetness"]; // 0 si absent
        faders[FaderVolume] = [defaults objectForKey:@"MainVolume"] ? [defaults floatForKey:@"MainVolume"] : 1;
        bypass = [defaults boolForKey:@"EQ_Bypass"];
        [self computeCurves];
        
        // Le moteur part des mêmes réglages que l'écran
        [owner applyPoints:points count:count];
        [owner applyReverb:faders[FaderReverb]];
        [owner applyVolume:faders[FaderVolume]];
        [owner applyBypass:bypass];
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

#pragma mark Les points

- (void)computeCurves
{
    for (int x = 0; x < kColumns; x++)
    {
        float freq = freqOfX(kGraphX + x * 2);
        total[x] = 0;
        for (int i = 0; i < count; i++) total[x] += curves[i][x] = eqGainAt(&points[i], 1, freq, 44100);
    }
}

- (void)pointsChanged
{
    [self computeCurves];
    [owner applyPoints:points count:count];
    [self setNeedsDisplay:YES];
}

- (NSPoint)placeOf:(EqPoint)p
{
    return NSMakePoint(xOfFreq(p.freq), yOfGain(eqHasGain(p.type) ? p.gain : 0));
}

- (int)pointAt:(NSPoint)mouse
{
    int best = -1;
    CGFloat nearest = kReach;
    for (int i = count - 1; i >= 0; i--)
    {
        NSPoint p = [self placeOf:points[i]];
        CGFloat distance = hypot(mouse.x - p.x, mouse.y - p.y);
        if (distance < nearest || (i == selected && distance <= nearest)) { best = i; nearest = distance; }
    }
    return best;
}

- (void)moveSelectedTo:(NSPoint)mouse
{
    EqPoint *p = &points[selected];
    p->freq = within(freqOfX(mouse.x), kLowest, kHighest);
    if (eqHasGain(p->type))
    {
        p->gain = within(gainOfY(mouse.y), -kRange, kRange);
        if (fabsf(p->gain) < 0.4f) p->gain = 0; // 0 dB est facile à retrouver
    }
    [self pointsChanged];
}

- (void)addPointAt:(NSPoint)mouse
{
    if (count == kEqMaxPoints)
    {
        NSBeep();
        return;
    }
    // La première couleur que personne n'utilise
    int color = 0;
    for (int i = 0; i < count && color < 8; i++) if (colors[i] == color) { color++; i = -1; }
    colors[count] = color < 8 ? color : count % 8;
    points[count] = (EqPoint){ EqBell, 1000, 0, 1 };
    selected = count++;
    removedCount = 0;
    [self moveSelectedTo:mouse];
}

- (void)removeSelected
{
    if (selected < 0) return;
    for (int i = selected; i < count - 1; i++)
    {
        points[i] = points[i + 1];
        colors[i] = colors[i + 1];
    }
    count--;
    selected = -1;
    [self pointsChanged];
}

- (void)setWidth:(float)width
{
    if (selected < 0 || !eqHasWidth(points[selected].type)) return;
    points[selected].width = within(width, 0.05f, 5);
    [self pointsChanged];
}

// CLEAR enlève tout ; juste après, le même bouton remet tout en place
- (void)clearOrUndo
{
    BOOL undo = count == 0 && removedCount > 0;
    if (!undo && count == 0) return;
    if (undo)
    {
        count = removedCount;
        memcpy(points, removed, sizeof(points));
        removedCount = 0;
    }
    else
    {
        removedCount = count;
        memcpy(removed, points, sizeof(points));
        count = 0;
    }
    selected = -1;
    [self pointsChanged];
}

#pragma mark Les fichiers

- (void)rememberName:(NSString *)path
{
    NSString *name = [[[path lastPathComponent] stringByDeletingPathExtension] copy];
    [fileName release];
    fileName = name;
}

- (void)saveSettings
{
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setTitle:L(@"Save Equalizer")];
    [panel setAllowedFileTypes:[NSArray arrayWithObject:eqFileExtension]];
    [panel setNameFieldStringValue:fileName ? fileName : L(@"My Equalizer")];
    if (runPanel(panel, equalizerFolder) == NSModalResponseOK) [self saveTo:[[panel URL] path]];
    [[self window] makeKeyAndOrderFront:nil];
}

- (void)saveTo:(NSString *)path
{
    if (eqWriteFile(path, points, count)) [self rememberName:path];
    else [darkAlert runWithTitle:L(@"The equalizer was not saved") message:L(@"KSS-X can't write in this folder.") notes:nil
                         buttons:[NSArray arrayWithObject:L(@"OK")]];
}

- (void)openSettings
{
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:L(@"Open Equalizer")];
    [panel setAllowedFileTypes:[NSArray arrayWithObject:eqFileExtension]];
    if (runPanel(panel, equalizerFolder) == NSModalResponseOK) [self openFrom:[[panel URL] path]];
    [[self window] makeKeyAndOrderFront:nil];
}

- (void)openFrom:(NSString *)path
{
    EqPoint fresh[kEqMaxPoints];
    int found;
    if (!eqReadFile(path, fresh, &found))
    {
        [darkAlert runWithTitle:L(@"The equalizer was not opened") message:L(@"This file is not a KSS-X equalizer.") notes:nil
                        buttons:[NSArray arrayWithObject:L(@"OK")]];
        return;
    }
    memcpy(points, fresh, sizeof(EqPoint) * found);
    count = found;
    for (int i = 0; i < count; i++) colors[i] = i % 8;
    selected = -1;
    removedCount = 0;
    [self rememberName:path];
    [self pointsChanged];
}

#pragma mark Emplacements

- (NSRect)bypassRect { return NSMakeRect(kGraphX + kGraphW - 66, kPanelY + 9, 66, 22); }
- (NSRect)clearRect  { return NSMakeRect(kGraphX + kGraphW - 66 - 6 - 66, kPanelY + 9, 66, 22); }
- (NSRect)saveRect   { return NSMakeRect(kGraphX + kGraphW - 66 - 6 - 66 - 18 - 60, kPanelY + 9, 60, 22); }
- (NSRect)openRect   { return NSMakeRect(kGraphX + kGraphW - 66 - 6 - 66 - 18 - 60 - 6 - 60, kPanelY + 9, 60, 22); }

// Tous de la même largeur s'ils tiennent, comme en anglais ; sinon, chacun à la taille de son texte
- (NSRect)typeRect:(int)type
{
    CGFloat widths[EqTypeCount], x = kGraphX;
    BOOL same = YES;
    for (int i = 0; i < EqTypeCount; i++)
    {
        CGFloat text = ceil([L(kTypeNames[i]) sizeWithAttributes:textStyle(10, YES, 0)].width);
        widths[i] = text + 14 < 40 ? 40 : text + 14;
        if (text + 8 > 74) same = NO;
    }
    for (int i = 0; i < type; i++) x += (same ? 74 : widths[i]) + 4;
    return NSMakeRect(x, kStripY, same ? 74 : widths[type], 22);
}

- (CGFloat)centerOf:(int)fader { return kOutX + 12 + 66 * (fader + 0.5); }
- (float)highestOf:(int)fader { return fader == FaderReverb ? 100 : 1; }

- (int)faderAt:(NSPoint)p
{
    if (p.y < kFaderY - 12 || p.y > kFaderY + kFaderH + 12) return -1;
    for (int i = 0; i < FaderCount; i++)
        if (fabs(p.x - [self centerOf:i]) <= 22) return i;
    return -1;
}

- (void)setFader:(int)fader value:(float)value
{
    faders[fader] = within(value, 0, [self highestOf:fader]);
    if (fader == FaderReverb) [owner applyReverb:faders[fader]];
    else [owner applyVolume:faders[fader]];
    [self setNeedsDisplay:YES];
}

#pragma mark Souris et clavier

- (void)toggleBypass
{
    bypass = !bypass;
    [owner applyBypass:bypass];
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    draggedFader = -1;
    draggingPoint = draggingWidth = NO;
    [[self window] makeFirstResponder:self];
    
    if (NSPointInRect(p, [self bypassRect])) { [self toggleBypass]; return; }
    
    int fader = [self faderAt:p];
    if (fader >= 0)
    {
        // Double-clic : retour à zéro. Pas pour le volume, qui remonterait d'un coup.
        if ([event clickCount] == 2 && fader == FaderReverb) { [self setFader:fader value:0]; return; }
        draggedFader = fader;
        grabbed = p;
        grabbedValue = faders[fader];
        return;
    }
    
    // Au tour suivant : le clic doit être fini avant d'ouvrir un panneau
    if (NSPointInRect(p, [self openRect])) { [self performSelector:@selector(openSettings) withObject:nil afterDelay:0]; return; }
    if (NSPointInRect(p, [self saveRect]))
    {
        if (count > 0) [self performSelector:@selector(saveSettings) withObject:nil afterDelay:0];
        return;
    }
    
    if (bypass) return; // égaliseur contourné : ses points sont bloqués
    
    if (NSPointInRect(p, [self clearRect])) { [self clearOrUndo]; return; }
    for (int type = 0; type < EqTypeCount; type++)
    {
        if (selected < 0 || !NSPointInRect(p, [self typeRect:type])) continue;
        points[selected].type = (EqType)type;
        [self pointsChanged];
        return;
    }
    
    int point = [self pointAt:p];
    if (point < 0 && !NSPointInRect(p, graphRect())) return; // à côté : on garde le point choisi
    selected = point;
    
    if ([event clickCount] == 2)
    {
        if (point >= 0) { [self removeSelected]; return; }
        [self addPointAt:p]; // et on peut le tirer tout de suite
    }
    [self setNeedsDisplay:YES];
    if (selected < 0) return;
    
    draggingWidth = ([event modifierFlags] & NSEventModifierFlagOption) != 0;
    draggingPoint = YES;
    grabbed = p;
    grabbedPoint = points[selected];
}

- (void)mouseDragged:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (draggedFader >= 0)
        [self setFader:draggedFader value:grabbedValue + (grabbed.y - p.y) / kFaderH * [self highestOf:draggedFader]];
    else if (draggingWidth)
        [self setWidth:grabbedPoint.width * exp2f((grabbed.y - p.y) / 60)];
    else if (draggingPoint)
    {
        // Le point suit la souris sans sauter dessous
        NSPoint from = [self placeOf:grabbedPoint];
        [self moveSelectedTo:NSMakePoint(from.x + p.x - grabbed.x, from.y + p.y - grabbed.y)];
    }
}

- (void)mouseUp:(NSEvent *)event
{
    draggedFader = -1;
    draggingPoint = draggingWidth = NO;
}

// La molette règle la largeur du point choisi, ou de celui qui est sous la souris
- (void)scrollWheel:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (bypass || !NSPointInRect(p, graphRect())) return;
    int point = [self pointAt:p];
    if (point >= 0 && !draggingPoint) selected = point;
    if (selected >= 0) [self setWidth:points[selected].width * exp2f(within([event deltaY], -10, 10) * 0.06f)];
}

- (void)keyDown:(NSEvent *)event
{
    NSString *keys = [event charactersIgnoringModifiers];
    unichar key = [keys length] ? [keys characterAtIndex:0] : 0;
    if ((key == NSDeleteCharacter || key == NSDeleteFunctionKey) && selected >= 0 && !bypass)
    {
        draggingPoint = draggingWidth = NO;
        [self removeSelected];
    }
    else [super keyDown:event];
}

#pragma mark Spectre

- (void)refreshSpectrum
{
    float fresh[kSpectrum];
    BOOL news = [soundSpectrum readHeights:fresh count:kSpectrum from:kLowest to:kHighest];
    
    // En pause : l'image se fige, sauf si les préférences demandent qu'elle retombe
    if (!news && ![[NSUserDefaults standardUserDefaults] boolForKey:@"EQ_SpectrumFalls"]) return;
    
    // Monte d'un coup et retombe en douceur
    NSTimeInterval now = [[NSProcessInfo processInfo] systemUptime];
    float fall = kFall * (float)MIN(now - updated, 0.5);
    updated = now;
    BOOL moved = NO;
    for (int i = 0; i < kSpectrum; i++)
    {
        float height = MAX(news ? fresh[i] : 0, heights[i] - fall);
        if (height != heights[i]) moved = YES;
        heights[i] = height;
    }
    if (moved) [self setNeedsDisplayInRect:graphRect()];
}

- (void)drawSpectrum
{
    NSBezierPath *area = [NSBezierPath bezierPath];
    CGFloat bottom = kGraphY + kGraphH, step = (CGFloat)kGraphW / kSpectrum;
    [area moveToPoint:NSMakePoint(kGraphX, bottom)];
    NSPoint last = NSMakePoint(kGraphX, bottom - heights[0] * kGraphH);
    [area lineToPoint:last];
    for (int i = 0; i < kSpectrum; i++)
    {
        // Une bosse douce d'une valeur à la suivante, plutôt que des dents de scie
        NSPoint next = NSMakePoint(kGraphX + (i + 0.5) * step, bottom - heights[i] * kGraphH);
        CGFloat half = (next.x - last.x) / 2;
        [area curveToPoint:next controlPoint1:NSMakePoint(last.x + half, last.y) controlPoint2:NSMakePoint(next.x - half, next.y)];
        last = next;
    }
    [area lineToPoint:NSMakePoint(kGraphX + kGraphW, last.y)];
    [area lineToPoint:NSMakePoint(kGraphX + kGraphW, bottom)];
    [area closePath];
    
    // Les couleurs du lecteur : bleu en bas, rose en haut
    [NSGraphicsContext saveGraphicsState];
    [area addClip];
    NSGradient *gradient = [[NSGradient alloc] initWithColorsAndLocations:
                            rgb(0xff5fa2, 0.62), 0.0, rgb(0xa65fd6, 0.50), 0.45, rgb(0x3f56c9, 0.34), 1.0, nil];
    [gradient drawFromPoint:NSMakePoint(kGraphX, kGraphY) toPoint:NSMakePoint(kGraphX, bottom) options:0];
    [gradient release];
    [NSGraphicsContext restoreGraphicsState];
}

#pragma mark Dessin

- (NSBezierPath *)pathOf:(const float *)curve
{
    NSBezierPath *path = [NSBezierPath bezierPath];
    for (int x = 0; x < kColumns; x++)
    {
        NSPoint p = NSMakePoint(kGraphX + x * 2, yOfGain(within(curve[x], -kRange * 2, kRange * 2)));
        if (x) [path lineToPoint:p]; else [path moveToPoint:p];
    }
    return path;
}

// L'aire entre une courbe et 0 dB
- (void)fillUnder:(NSBezierPath *)path color:(NSColor *)color
{
    NSBezierPath *area = [[path copy] autorelease];
    [area lineToPoint:NSMakePoint(kGraphX + kGraphW, yOfGain(0))];
    [area lineToPoint:NSMakePoint(kGraphX, yOfGain(0))];
    [area closePath];
    [color set];
    [area fill];
}

- (void)drawGrid
{
    static const int lines[] = { 30, 40, 50, 60, 70, 80, 90, 100, 200, 300, 400, 500, 600, 700, 800, 900, 1000,
                                 2000, 3000, 4000, 5000, 6000, 7000, 8000, 9000, 10000 };
    for (int i = 0; i < (int)(sizeof(lines) / sizeof(*lines)); i++)
    {
        BOOL strong = lines[i] == 100 || lines[i] == 1000 || lines[i] == 10000;
        [rgb(0xffffff, strong ? 0.13 : 0.045) set];
        NSRectFillUsingOperation(NSMakeRect(round(xOfFreq(lines[i])), kGraphY, 1, kGraphH), NSCompositingOperationSourceOver);
    }
    for (int gain = -18; gain <= 18; gain += 6)
    {
        [rgb(0xffffff, gain == 0 ? 0.28 : 0.07) set];
        NSRectFillUsingOperation(NSMakeRect(kGraphX, round(yOfGain(gain)), kGraphW, 1), NSCompositingOperationSourceOver);
    }
}

- (void)drawLabels
{
    static const int freqs[] = { 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000 };
    for (int i = 0; i < 10; i++)
    {
        NSString *name = freqs[i] < 1000 ? [NSString stringWithFormat:@"%d", freqs[i]] : [NSString stringWithFormat:@"%dk", freqs[i] / 1000];
        drawText(name, xOfFreq(freqs[i]), kGraphY + kGraphH + 12, i == 0 ? 0 : i == 9 ? 1 : 0.5, 10, NO, 0x8d95a0);
    }
    for (int gain = -24; gain <= 24; gain += 12)
        drawText(gain ? [NSString stringWithFormat:@"%+d", gain] : @"0", kGraphX - 7,
                 yOfGain(gain) + (gain == 24 ? 5 : gain == -24 ? -5 : 0), 1, 10, NO, 0x8d95a0);
}

- (void)drawGraph
{
    fillRound(NSInsetRect(graphRect(), -1, -1), 5, rgb(0x0d0f12, 1));
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:graphRect() xRadius:4 yRadius:4] addClip];
    [rgb(0x12151a, 1) set];
    NSRectFill(graphRect());
    
    [self drawSpectrum];
    [self drawGrid];
    
    // Chaque point et sa propre courbe, puis le résultat
    for (int i = 0; i < count; i++)
    {
        int color = bypass ? 0x7b838e : kPalette[colors[i]];
        NSBezierPath *path = [self pathOf:curves[i]];
        [self fillUnder:path color:rgb(color, i == selected ? 0.26 : 0.10)];
        [rgb(color, i == selected ? 0.8 : 0.35) set];
        [path setLineWidth:1];
        [path stroke];
    }
    NSBezierPath *path = [self pathOf:total];
    [path setLineJoinStyle:NSLineJoinStyleRound];
    if (!bypass)
    {
        [rgb(0x4fb7ff, 0.25) set]; // un halo autour de la courbe
        [path setLineWidth:6];
        [path stroke];
    }
    [rgb(bypass ? 0x7b838e : 0xeaf6ff, 1) set];
    [path setLineWidth:2];
    [path stroke];
    
    for (int i = 0; i < count; i++) if (i != selected) [self drawPoint:i];
    if (selected >= 0) [self drawPoint:selected];
    if (![vstRack works:ChainEQ])
    {
        // Retiré du rack : ce qu'on règle ici ne s'entend pas
        [rgb(0x12151a, 0.72) set];
        NSRectFillUsingOperation(graphRect(), NSCompositingOperationSourceOver);
        drawText(L(@"The equalizer is not in the effects rack."), NSMidX(graphRect()), kGraphY + 28, 0.5, 13, YES, 0xffc83d);
    }
    [NSGraphicsContext restoreGraphicsState];
}

- (void)drawPoint:(int)i
{
    NSPoint p = [self placeOf:points[i]];
    int color = bypass ? 0x7b838e : kPalette[colors[i]];
    CGFloat r = i == selected ? 8 : 6;
    if (i == selected)
    {
        [rgb(color, 0.3) set];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(p.x - 13, p.y - 13, 26, 26)] fill];
    }
    [rgb(0x0d0f12, 1) set];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(p.x - r - 1.5, p.y - r - 1.5, r * 2 + 3, r * 2 + 3)] fill];
    [rgb(color, 1) set];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(p.x - r, p.y - r, r * 2, r * 2)] fill];
    if (i != selected) return;
    [rgb(0xffffff, 1) set];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(p.x - 3, p.y - 3, 6, 6)] fill];
}

// Sous le graphique : la forme du point choisi et ses valeurs, ou le mode d'emploi
- (void)drawStrip
{
    BOOL live = selected >= 0 && !bypass;
    for (int type = 0; type < EqTypeCount; type++)
    {
        BOOL lit = live && points[selected].type == (EqType)type;
        drawButton(L(kTypeNames[type]), [self typeRect:type], lit ? 0x4fb7ff : live ? 0x31363e : 0x282c33,
                   lit ? 0x101214 : live ? 0xd6dae0 : 0x5a626e);
    }
    
    CGFloat right = kGraphX + kGraphW, y = kStripY + 11;
    if (!live)
    {
        if (!bypass) drawText(L(@"Double-click: add or remove a point     Scroll: width"), right, y, 1, 11, NO, 0x8d95a0);
        return;
    }
    EqPoint p = points[selected];
    NSMutableString *values = [NSMutableString stringWithString:p.freq < 1000 ? [NSString stringWithFormat:@"%.0f Hz", p.freq]
                                                                              : [NSString stringWithFormat:@"%.2f kHz", p.freq / 1000]];
    if (eqHasGain(p.type))  [values appendFormat:@"      %+.1f dB", p.gain];
    if (eqHasWidth(p.type)) [values appendFormat:[@"      " stringByAppendingString:L(@"%.2f oct")], p.width];
    drawText(values, right, y, 1, 12, YES, 0xf2f4f7);
}

- (void)drawFader:(int)fader
{
    CGFloat x = [self centerOf:fader], y = kFaderY + kFaderH * (1 - faders[fader] / [self highestOf:fader]);
    
    [rgb(0x5a626e, 1) set];
    for (int m = 0; m <= 4; m++) NSRectFill(NSMakeRect(x - 11, round(kFaderY + kFaderH * m / 4), 22, 1));
    fillRound(NSMakeRect(x - 2.5, kFaderY - 4, 5, kFaderH + 8), 2, rgb(0x0d0f12, 1));
    fillRound(NSMakeRect(x - 1.5, y, 3, kFaderY + kFaderH + 2 - y), 1.5, rgb(fader != FaderReverb ? 0x3ddc84 : [vstRack works:ChainReverb] ? 0x5fe0d0 : 0x5a626e, 1)); // grise : la réverbération est contournée ou absente
    fillRound(NSMakeRect(x - 13, y - 9, 26, 19), 3, rgb(0x0d0f12, 1));
    fillRound(NSMakeRect(x - 12, y - 8, 24, 16), 2.5, rgb(0xd6dae0, 1));
    [rgb(0x15181c, 1) set];
    NSRectFill(NSMakeRect(x - 12, y - 0.75, 24, 1.5));
    
    drawText(fader == FaderReverb ? L(@"Reverb") : L(@"Volume"), x, 68, 0.5, 11, YES, 0xf2f4f7);
    drawText([NSString stringWithFormat:@"%.0f %%", faders[fader] * 100 / [self highestOf:fader]], x, kFaderY + kFaderH + 24, 0.5, 10, NO, 0xf2f4f7);
    drawText(fader == FaderReverb ? L(@"dry / wet") : L(@"master"), x, kFaderY + kFaderH + 42, 0.5, 10, NO, 0x8d95a0);
}

- (void)drawRect:(NSRect)dirty
{
    // Trente fois par seconde, seul le graphique change
    if (NSContainsRect(graphRect(), dirty))
    {
        [self drawGraph];
        return;
    }
    
    CGFloat panelH = kViewH - kPanelY * 2;
    [rgb(0x15181c, 1) set];
    NSRectFill([self bounds]);
    fillRound(NSMakeRect(kEqX, kPanelY, kEqW, panelH), 8, rgb(0x23272d, 1));
    fillRound(NSMakeRect(kOutX, kPanelY, kOutW, panelH), 8, rgb(0x23272d, 1));
    
    [L(@"Equalizer") drawAtPoint:NSMakePoint(kEqX + 13, kPanelY + 11) withAttributes:textStyle(13, YES, 0xf2f4f7)];
    drawButton(L(@"BYPASS"), [self bypassRect], bypass ? 0xffc83d : 0x31363e, bypass ? 0x101214 : 0xa9b0ba);
    BOOL undo = count == 0 && removedCount > 0, usable = !bypass && (count > 0 || undo);
    drawButton(L(@"OPEN"), [self openRect], 0x31363e, 0xa9b0ba);
    drawButton(L(@"SAVE"), [self saveRect], count > 0 ? 0x31363e : 0x282c33, count > 0 ? 0xa9b0ba : 0x5a626e);
    drawButton(undo ? L(@"UNDO") : L(@"CLEAR"), [self clearRect], usable ? 0x31363e : 0x282c33, usable ? 0xa9b0ba : 0x5a626e);
    
    [self drawLabels];
    [self drawGraph];
    [self drawStrip];
    
    [rgb(0x15181c, 1) set];
    NSRectFill(NSMakeRect(kOutX + kOutW / 2, 62, 1, kViewH - kPanelY - 12 - 62));
    for (int i = 0; i < FaderCount; i++) [self drawFader:i];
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
        [window setTitle:L(@"Effects")];
        [window setReleasedWhenClosed:NO];
        [window setContentView:view];
        [window setInitialFirstResponder:view];
        [window setBackgroundColor:rgb(0x15181c, 1)];
        [window setDelegate:self];
#ifdef __APPLE__
        [window setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]];
        [window setTitlebarAppearsTransparent:YES];
#endif
        [window center];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(rackChanged:) name:rackChanged object:nil];
        [window setFrameAutosaveName:@"effectsParametric"]; // plus large que l'ancienne : elle a sa propre place
    }
    return self;
}

#pragma mark Le spectre ne tourne que si la fenêtre est ouverte

- (void)showWindow:(id)sender
{
    [super showWindow:sender];
    if (spectrumTimer) return;
    spectrumTimer = [NSTimer timerWithTimeInterval:1.0 / 30 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:spectrumTimer forMode:NSRunLoopCommonModes];
}

- (void)tick:(NSTimer *)timer
{
#ifdef __APPLE__
    if (!([[self window] occlusionState] & NSWindowOcclusionStateVisible)) return;
#endif
    [view refreshSpectrum];
}

- (void)windowWillClose:(NSNotification *)notification
{
    [spectrumTimer invalidate];
    spectrumTimer = nil;
}

#pragma mark Vers le moteur

// view est encore nul pendant l'initialisation : inutile d'enregistrer ce qu'on vient de relire

- (void)applyPoints:(const EqPoint *)points count:(int)count
{
    if (view) eqSave(points, count);
    [_coordinator setEqualizerPoints:points count:count];
}

- (void)applyReverb:(float)value
{
    if (view) [[NSUserDefaults standardUserDefaults] setFloat:value forKey:@"reverbWetness"];
    [_coordinator setReverbWetness:[NSNumber numberWithFloat:value]];
}

- (void)applyVolume:(float)value
{
    if (view) [[NSUserDefaults standardUserDefaults] setFloat:value forKey:@"MainVolume"];
    [_coordinator volumeChange:[NSNumber numberWithFloat:value]];
}

- (void)applyBypass:(BOOL)bypass
{
    if (view) [[NSUserDefaults standardUserDefaults] setBool:bypass forKey:@"EQ_Bypass"];
    
    // Malgré son nom, le moteur attend 1 pour contourner l'égaliseur
    [_coordinator setEqualizerEnabled:[NSNumber numberWithInt:bypass ? 1 : 0]];
    [[NSNotificationCenter defaultCenter] postNotificationName:rackChanged object:nil];
}

- (void)toggleBypass { [view toggleBypass]; }

- (void)rackChanged:(NSNotification *)notification { [view setNeedsDisplay:YES]; }

@end
