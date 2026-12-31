#import "scoreView.h"
#import "scoreGlyphs.h"
#import "localized.h"
#include <math.h>

enum { kPaper = 0xf8f4ea, kSidePaper = 0xefe9da, kInk = 0x2b2622, kLine = 0xa9a192, kFaded = 0x8a8274 };

static const CGFloat kSpace = 8;            // entre deux lignes
static const CGFloat kBarGap = 15;          // après une barre de mesure, la place d'une altération
static const CGFloat kStem = 28;            // une queue : trois interlignes et demi

static NSColor *rgb(int hex, CGFloat alpha)
{
    return [NSColor colorWithCalibratedRed:((hex >> 16) & 255) / 255.0
                                     green:((hex >> 8) & 255) / 255.0
                                      blue:(hex & 255) / 255.0 alpha:alpha];
}

int scoreInk(int chip)
{
    static const int inks[] = { 0x0b8a4b, 0x1269bd, 0xa86f00, 0xa86f00, 0xc7431f, 0x7046cf, 0xc02f79 };
    return inks[chip];
}

NSString *scoreVoiceName(int chip, int number)
{
    static const char *names[] = { "PSG", "SCC", "OPLL", "DRUM", "OPL", "FM", "W" };
    return chip == TRACK_DRUMS ? @"DRUM" : [NSString stringWithFormat:@"%s%d", names[chip], number - 1];
}

// ---------------------------------------------------------------------------
// Les signes
// ---------------------------------------------------------------------------
static CGFloat glyphWidth(int glyph, CGFloat size) { return kGlyphWidths[glyph] * size / 250; }

// x, y : l'origine du signe, sur sa ligne. La vue est retournée, les signes non.
static void drawGlyph(int glyph, CGFloat x, CGFloat y, CGFloat size)
{
    static NSBezierPath *kept[GlyphCount];
    if (kept[glyph] == nil)
    {
        NSBezierPath *path = [[NSBezierPath alloc] init];
        const int16_t *p = kGlyphs[glyph];
#define POINT(i) NSMakePoint(p[(i) * 2 + 1] / 250.0, -p[(i) * 2 + 2] / 250.0)
        while (*p)
        {
            if (*p == 'M')      { [path moveToPoint:POINT(0)]; p += 3; }
            else if (*p == 'L') { [path lineToPoint:POINT(0)]; p += 3; }
            else if (*p == 'C') { [path curveToPoint:POINT(2) controlPoint1:POINT(0) controlPoint2:POINT(1)]; p += 7; }
            else                { [path closePath]; p++; }
        }
#undef POINT
        kept[glyph] = path;
    }
    NSAffineTransform *move = [NSAffineTransform transform];
    [move translateXBy:x yBy:y];
    [move scaleBy:size];
    [[move transformBezierPath:kept[glyph]] fill];
}

static void bar(CGFloat x, CGFloat y, CGFloat w, CGFloat h) { NSRectFill(NSMakeRect(x, y, w, h)); }

static void drawStaff(CGFloat x, CGFloat width, CGFloat top)
{
    [rgb(kLine, 1) set];
    for (int i = 0; i < 5; i++) bar(x, top + i * kSpace, width, 1);
}

// Une place de la portée, en y
static CGFloat yOf(CGFloat top, int place) { return top + 4 * kSpace - place * kSpace / 2 + 0.5; }

// ---------------------------------------------------------------------------
@implementation scorePaper

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

// Le tempo de deux mesures, à partir de la nième
- (double)tempoOf:(int)n
{
    const int from = SHEET_measure(sheet, n), to = MIN(SHEET_measure(sheet, n + 2), MAX(sheet->end, from + 1));
    const double frames = SHEET_frame(sheet, to) - SHEET_frame(sheet, from);
    // La même unité que le tempo de l'en-tête : sheet->step images par pas
    return frames > 0 ? sheet->tempo * (to - from) / (frames * sheet->per_frame) : sheet->tempo;
}

- (void)findTempos
{
    if (!sheet->varies) return;
    const int measures = SHEET_measure_count(sheet);
    double last = 0;
    for (int n = 0; n < measures && tempoCount < 64; n++)
    {
        const double here = [self tempoOf:n], next = n + 1 < measures ? [self tempoOf:n + 1] : here;
        // Écrit quand il a vraiment changé, et une fois qu'il s'est posé
        if (last > 0 && (fabs(here / last - 1) < 0.025 || fabs(next / here - 1) > 0.02)) continue;
        tempoAt[tempoCount] = n;
        tempos[tempoCount++] = (int)round(here);
        last = here;
    }
}

- (void)showSheet:(const SHEET *)newSheet
{
    sheet = newSheet;
    now = -1;
    frame = -1;
    tall = 0;
    tempoCount = 0;
    if (sheet == NULL) return;
    [self findTempos];
    
    // La valeur la plus courte qui compte vraiment règle l'écartement
    int counts[400] = { 0 }, total = 0, sum = 0, shortest = QUARTER;
    for (int i = 0; i < sheet->item_count; i++)
    {
        const SHEET_ITEM *item = &sheet->items[i];
        if (item->heads == 0) continue;
        counts[MIN(399, item->length)]++;
        total++;
    }
    for (int i = 0; i < 400; i++)
    {
        sum += counts[i];
        if (sum > total * 0.03) { shortest = i; break; }
    }
    perUnit = MIN(3.2, MAX(0.9, 22.0 / MAX(1, shortest)));
    
    CGFloat y = tempoCount ? 34 : 14; // la place des tempos
    for (int v = 0; v < sheet->voice_count; v++)
    {
        const SHEET_VOICE *voice = &sheet->voices[v];
        y += 26 + MAX(0, MIN(voice->high, 18) - 8) * kSpace / 2;
        tops[v] = round(y);
        y += 4 * kSpace + 26 + MAX(0, -MAX(voice->low, -10)) * kSpace / 2;
    }
    tall = y + 14;
}

- (CGFloat)measureX:(int)n { return 12 + SHEET_measure(sheet, n) * perUnit + (n + 1) * kBarGap; }

static int measureAt(const SHEET *sheet, double at)
{
    if (at < sheet->start) return 0;
    return (int)((at - sheet->start) / sheet->measure) + (sheet->start > 0);
}

// Dans le dernier demi-temps d'une mesure, le curseur rattrape la place prise par la barre
- (CGFloat)xOf:(double)at
{
    if (at < 0) at = 0;
    const int n = measureAt(sheet, at), first = SHEET_measure(sheet, n), next = SHEET_measure(sheet, n + 1);
    const double last = next - MIN(12, next - first);
    if (at <= last) return [self measureX:n] + (at - first) * perUnit;
    const CGFloat from = [self measureX:n] + (last - first) * perUnit, to = [self measureX:n + 1];
    return from + (to - from) * (at - last) / (next - last);
}

- (double)atX:(CGFloat)x
{
    int n = 0;
    while (n + 1 < SHEET_measure_count(sheet) && [self measureX:n + 1] <= x) n++;
    return MAX(SHEET_measure(sheet, n), MIN(SHEET_measure(sheet, n + 1), SHEET_measure(sheet, n) + (x - [self measureX:n]) / perUnit));
}

// La note la plus proche de la souris, dans la portée visée
- (const SHEET_ITEM *)itemAt:(NSPoint)where
{
    const SHEET_ITEM *best = NULL;
    CGFloat nearest = 24;
    for (int v = 0; sheet && v < sheet->voice_count; v++)
    {
        const SHEET_ITEM *items = &sheet->items[sheet->voices[v].first];
        for (int i = 0; i < sheet->voices[v].count; i++)
        {
            if (items[i].heads == 0 || (i && items[i - 1].tied)) continue; // le début de la note, pas sa suite
            const CGFloat high = fabs(yOf(tops[v], items[i].place[0]) - where.y);
            if (high > 50) continue;
            const CGFloat far = fabs([self noteX:&items[i]] + 5 - where.x) + high * 0.3;
            if (far < nearest) nearest = far, best = &items[i];
        }
    }
    return best;
}

- (NSMenu *)menuForEvent:(NSEvent *)event
{
    const SHEET_ITEM *item = [self itemAt:[self convertPoint:[event locationInWindow] fromView:nil]];
    if (item == NULL) return nil;
    picked = item->from;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    NSMenuItem *start = [[[NSMenuItem alloc] initWithTitle:L(@"Start a measure on this note") action:@selector(startMeasure:) keyEquivalent:@""] autorelease];
    [start setTarget:[[self window] delegate]];
    [menu addItem:start];
    return menu;
}

- (CGFloat)noteX:(const SHEET_ITEM *)item { return [self measureX:item->measure] + (item->at - SHEET_measure(sheet, item->measure)) * perUnit; }

- (NSSize)wanted
{
    if (sheet == NULL) return NSZeroSize;
    return NSMakeSize([self measureX:SHEET_measure_count(sheet)] + 40, tall);
}

- (BOOL)isLit:(const SHEET_ITEM *)item { return frame >= item->from && frame < item->until; }

- (void)inkFor:(const SHEET_ITEM *)item chip:(int)chip { [rgb([self isLit:item] ? scoreInk(chip) : kInk, 1) set]; }

// Le bout de la queue d'une note seule
static CGFloat stemEnd(const SHEET_ITEM *item, CGFloat top)
{
    const int far = item->up ? item->place[item->heads - 1] : item->place[0]; // les têtes vont de bas en haut
    CGFloat y = yOf(top, far) + (item->up ? -kStem : kStem);
    if (item->value > 4) y += (item->up ? -1 : 1) * (item->value - 4) * 5;
    // Une note loin de la portée garde une queue qui touche la ligne du milieu
    const CGFloat middle = yOf(top, 4);
    return item->up ? MIN(y, middle) : MAX(y, middle);
}

static CGFloat stemX(const SHEET_ITEM *item, CGFloat x) { return item->up ? x + 295 * kSpace / 250 - 1.1 : x; }

- (void)drawHeads:(const SHEET_ITEM *)item x:(CGFloat)x top:(CGFloat)top chip:(int)chip
{
    for (int h = 0; h < item->heads; h++)
    {
        const int place = item->place[h];
        const CGFloat y = yOf(top, place);
        [rgb(kLine, 1) set];
        for (int line = 10; line <= place; line += 2) bar(x - 3, yOf(top, line) - 0.5, 15.5, 1);
        for (int line = -2; line >= place; line -= 2) bar(x - 3, yOf(top, line) - 0.5, 15.5, 1);
        [self inkFor:item chip:chip];
        const int glyph = item->head[h] == HEAD_X ? (item->value < 2 ? GlyphHeadXOpen : GlyphHeadX)
                        : item->value == 0 ? GlyphHeadWhole : item->value == 1 ? GlyphHeadHalf : GlyphHeadBlack;
        drawGlyph(glyph, x, y, kSpace);
        if (item->sign[h] != SIGN_NONE)
        {
            const int sign = item->sign[h], mark = sign == 0 ? GlyphNatural : sign > 0 ? GlyphSharp : GlyphFlat;
            CGFloat left = x - 2.5;
            for (int i = 0; i < MAX(1, abs(sign)); i++)
            {
                left -= glyphWidth(mark, kSpace) + (i ? 0.5 : 0);
                drawGlyph(mark, left, y, kSpace);
            }
        }
        for (int i = 0; i < item->dots; i++) // entre deux lignes, jamais dessus
            drawGlyph(GlyphDot, x + glyphWidth(glyph, kSpace) + 3 + i * 5, y - (place & 1 ? 0 : kSpace / 2), kSpace);
    }
}

- (void)drawRest:(const SHEET_ITEM *)item x:(CGFloat)x top:(CGFloat)top
{
    static const int rests[] = { GlyphRestWhole, GlyphRestHalf, GlyphRestQuarter, GlyphRest8, GlyphRest16, GlyphRest32, GlyphRest64 };
    const int glyph = rests[MIN(6, item->value)];
    if (item->length == sheet->measure && item->value == 0) x += item->length * perUnit / 2 - glyphWidth(glyph, kSpace) / 2 - kBarGap / 2;
    [rgb(kFaded, 1) set];
    drawGlyph(glyph, x, yOf(top, item->value == 0 ? 6 : 4), kSpace);
    for (int i = 0; i < item->dots; i++) drawGlyph(GlyphDot, x + glyphWidth(glyph, kSpace) + 3, yOf(top, 5), kSpace);
}

- (void)drawThree:(CGFloat)x y:(CGFloat)y
{
    [rgb(kInk, 1) set];
    drawGlyph(GlyphThree, x - 5, y, kSpace);
}

// Un groupe de notes sous les mêmes barres
- (void)drawBeam:(const SHEET_ITEM *)items count:(int)count top:(CGFloat)top chip:(int)chip
{
    const BOOL up = items[0].up;
    const CGFloat first = stemX(&items[0], [self noteX:&items[0]]), last = stemX(&items[count - 1], [self noteX:&items[count - 1]]);
    int most = 3;
    for (int i = 0; i < count; i++) most = MAX(most, items[i].value);
    
    // La pente suit la mélodie, sans excès ; puis on écarte la barre pour que chaque queue soit assez longue
    CGFloat slope = yOf(top, items[count - 1].place[0]) - yOf(top, items[0].place[0]);
    slope = MAX(-kSpace * 0.9, MIN(kSpace * 0.9, slope * 0.4)) / MAX(1, last - first);
    CGFloat level = up ? 1e9 : -1e9;
    for (int i = 0; i < count; i++)
    {
        const int far = up ? items[i].place[items[i].heads - 1] : items[i].place[0];
        const CGFloat need = yOf(top, far) + (up ? -1 : 1) * (kStem - 4 + (most - 3) * 4) - slope * (stemX(&items[i], [self noteX:&items[i]]) - first);
        level = up ? MIN(level, need) : MAX(level, need);
    }
    level = up ? MIN(level, yOf(top, 4)) : MAX(level, yOf(top, 4));
    
    for (int i = 0; i < count; i++)
    {
        const CGFloat x = [self noteX:&items[i]], sx = stemX(&items[i], x), end = level + slope * (sx - first);
        const CGFloat from = yOf(top, up ? items[i].place[0] : items[i].place[items[i].heads - 1]);
        [self drawHeads:&items[i] x:x top:top chip:chip];
        [self inkFor:&items[i] chip:chip];
        bar(sx, MIN(from, end), 1.1, fabs(end - from));
    }
    [rgb(kInk, 1) set];
    const CGFloat thick = 4, gap = 6.2;
    for (int depth = 3; depth <= most; depth++)
    {
        const CGFloat shift = (depth - 3) * gap * (up ? 1 : -1) - (up ? 0 : thick);
        for (int i = 0; i < count; i++)
        {
            if (items[i].value < depth) continue;
            int j = i;
            while (j + 1 < count && items[j + 1].value >= depth) j++;
            CGFloat a = stemX(&items[i], [self noteX:&items[i]]), b = stemX(&items[j], [self noteX:&items[j]]);
            if (i == j) // seule : un bout de barre, du côté du groupe
            {
                if (i) b = a, a -= 7;
                else b = a + 7;
            }
            b += 1.1;
            const CGFloat ya = level + slope * (a - first) + shift, yb = level + slope * (b - first) + shift;
            NSBezierPath *path = [NSBezierPath bezierPath];
            [path moveToPoint:NSMakePoint(a, ya)];
            [path lineToPoint:NSMakePoint(b, yb)];
            [path lineToPoint:NSMakePoint(b, yb + thick)];
            [path lineToPoint:NSMakePoint(a, ya + thick)];
            [path closePath];
            [path fill];
            i = j;
        }
    }
    if (items[0].triplet) [self drawThree:(first + last) / 2 y:level + slope * (last - first) / 2 + (up ? -4 : 15)];
}

- (void)drawTieFrom:(const SHEET_ITEM *)item to:(const SHEET_ITEM *)next top:(CGFloat)top
{
    [rgb(kInk, 1) set];
    for (int h = 0; h < item->heads; h++)
    {
        const CGFloat side = item->up ? 1 : -1, y = yOf(top, item->place[h]) + side * 6;
        const CGFloat a = [self noteX:item] + 7, b = [self noteX:next] + 2, bend = MIN(8, 4 + (b - a) * 0.05);
        NSBezierPath *path = [NSBezierPath bezierPath];
        [path moveToPoint:NSMakePoint(a, y)];
        [path curveToPoint:NSMakePoint(b, y) controlPoint1:NSMakePoint(a + (b - a) * 0.25, y + side * bend) controlPoint2:NSMakePoint(b - (b - a) * 0.25, y + side * bend)];
        [path curveToPoint:NSMakePoint(a, y) controlPoint1:NSMakePoint(b - (b - a) * 0.25, y + side * (bend - 1.8)) controlPoint2:NSMakePoint(a + (b - a) * 0.25, y + side * (bend - 1.8))];
        [path closePath];
        [path fill];
    }
}

- (void)drawVoice:(const SHEET_VOICE *)voice top:(CGFloat)top from:(double)from to:(double)to
{
    const SHEET_ITEM *items = &sheet->items[voice->first];
    int low = 0, high = voice->count;
    while (high - low > 1)
    {
        const int middle = (low + high) / 2;
        if (items[middle].at <= from) low = middle;
        else high = middle;
    }
    while (low > 0 && items[low].beam && items[low - 1].beam == items[low].beam) low--;
    
    for (int i = low; i < voice->count && items[i].at <= to; i++)
    {
        const SHEET_ITEM *item = &items[i];
        const CGFloat x = [self noteX:item];
        if (item->heads == 0) { [self drawRest:item x:x top:top]; continue; }
        if (item->beam)
        {
            int count = 1;
            while (i + count < voice->count && items[i + count].beam == item->beam) count++;
            [self drawBeam:item count:count top:top chip:voice->chip];
            for (int j = 0; j < count; j++)
                if (item[j].tied && i + j + 1 < voice->count) [self drawTieFrom:&item[j] to:&item[j + 1] top:top];
            i += count - 1;
            continue;
        }
        [self drawHeads:item x:x top:top chip:voice->chip];
        if (item->value > 0)
        {
            const CGFloat sx = stemX(item, x), end = stemEnd(item, top);
            const CGFloat start = yOf(top, item->up ? item->place[0] : item->place[item->heads - 1]);
            [self inkFor:item chip:voice->chip];
            bar(sx, MIN(start, end), 1.1, fabs(end - start));
            if (item->value >= 3) drawGlyph(GlyphFlag8Up + (MIN(6, item->value) - 3) * 2 + (item->up ? 0 : 1), sx, end, kSpace);
            if (item->triplet && item->at % sheet->beat == 0) [self drawThree:x + 5 y:item->up ? end - 5 : end + 14];
        }
        if (item->tied && i + 1 < voice->count) [self drawTieFrom:item to:item + 1 top:top];
    }
}

- (void)drawRect:(NSRect)dirty
{
    [rgb(kPaper, 1) set];
    NSRectFill(dirty);
    if (sheet == NULL || sheet->voice_count == 0) return;
    
    const int measures = SHEET_measure_count(sheet), voices = sheet->voice_count;
    const CGFloat finish = [self measureX:measures] - kBarGap, top = tops[0], bottom = tops[voices - 1] + 4 * kSpace + 1;
    int first = 0;
    while (first + 1 < measures && [self measureX:first + 1] < NSMinX(dirty) - 20) first++;
    int last = first;
    while (last + 1 < measures && [self measureX:last + 1] < NSMaxX(dirty) + 20) last++;
    
    // La mesure en cours, à peine teintée
    if (now >= 0)
    {
        const int n = MIN(measures - 1, measureAt(sheet, now));
        [rgb(0xe9b949, 0.13) set];
        NSRectFillUsingOperation(NSMakeRect([self measureX:n] - kBarGap, top - 14, [self measureX:n + 1] - [self measureX:n], bottom - top + 28), NSCompositingOperationSourceOver);
    }
    
    for (int v = 0; v < voices; v++)
        if (tops[v] - 90 < NSMaxY(dirty) && tops[v] + 130 > NSMinY(dirty)) drawStaff(MAX(0, NSMinX(dirty)), MIN(finish, NSMaxX(dirty)) - MAX(0, NSMinX(dirty)), tops[v]);
    
    // Les barres, et le numéro des mesures
    NSDictionary *small = [NSDictionary dictionaryWithObjectsAndKeys:[NSFont systemFontOfSize:9], NSFontAttributeName, rgb(kFaded, 1), NSForegroundColorAttributeName, nil];
    const BOOL again = sheet->loop >= 0 && sheet->loop < sheet->end && (sheet->loop - sheet->start) % sheet->measure == 0;
    for (int n = first; n <= last + 1 && n <= measures; n++)
    {
        const CGFloat x = [self measureX:n] - kBarGap;
        [rgb(kInk, 0.75) set];
        if (n && n < measures) bar(x, top, 1, bottom - top);
        if (n < measures) [[NSString stringWithFormat:@"%d", n + 1] drawAtPoint:NSMakePoint(x + 3, top - 26) withAttributes:small];
        const BOOL opens = again && n < measures && SHEET_measure(sheet, n) == sheet->loop;
        if (n == measures || opens)
        {
            // La fin, ou une reprise : trait fin, trait épais, et les deux points du bon côté
            bar(opens ? x : x - 3, top, 3, bottom - top);
            bar(opens ? x + 5 : x - 6.5, top, 1, bottom - top);
            if (again) for (int v = 0; v < voices; v++) for (int place = 3; place <= 5; place += 2)
                drawGlyph(GlyphDot, opens ? x + 8 : x - 11, yOf(tops[v], place), kSpace);
        }
    }
    
    for (int i = 0; i < tempoCount; i++)
    {
        const CGFloat x = [self measureX:tempoAt[i]];
        if (x > NSMaxX(dirty) || x + 90 < NSMinX(dirty)) continue;
        [rgb(kInk, 1) set];
        drawGlyph(GlyphTempoQuarter, x + 12, top - 29, kSpace);
        if (sheet->beat != QUARTER) drawGlyph(GlyphDot, x + 23, top - 29, kSpace);
        [[NSString stringWithFormat:@"= %d", tempos[i]] drawAtPoint:NSMakePoint(x + 28, top - 42)
            withAttributes:[NSDictionary dictionaryWithObjectsAndKeys:[NSFont boldSystemFontOfSize:11], NSFontAttributeName, rgb(kInk, 1), NSForegroundColorAttributeName, nil]];
    }
    
    const double from = SHEET_measure(sheet, MAX(0, first - 1)), to = SHEET_measure(sheet, last + 1);
    for (int v = 0; v < voices; v++)
        if (tops[v] - 90 < NSMaxY(dirty) && tops[v] + 130 > NSMinY(dirty)) [self drawVoice:&sheet->voices[v] top:tops[v] from:from to:to];
    
    if (now >= 0)
    {
        [rgb(0xd8452e, 0.55) set];
        NSRectFillUsingOperation(NSMakeRect([self xOf:now] + 4, top - 14, 1.5, bottom - top + 28), NSCompositingOperationSourceOver);
    }
}

@end

// ---------------------------------------------------------------------------
@implementation scoreSide

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }

static const CGFloat kNameW = 52;

+ (CGFloat)widthFor:(const SHEET *)sheet { return kNameW + 34 + abs(sheet ? sheet->fifths : 0) * 8 + 26; }

- (void)drawRect:(NSRect)dirty
{
    [rgb(kSidePaper, 1) set];
    NSRectFill([self bounds]);
    const SHEET *sheet = paper->sheet;
    if (sheet == NULL || sheet->voice_count == 0) return;
    static const int clefs[] = { GlyphGClef, GlyphGClefUp, GlyphGClefDown, GlyphFClef, GlyphFClefUp, GlyphFClefDown, GlyphDrumClef };
    static const int clefPlaces[] = { 2, 2, 2, 6, 6, 6, 4 };
    // Où se placent les dièses et les bémols en clef de sol ; en clef de fa, deux places plus bas
    static const int sharps[] = { 8, 5, 9, 6, 3, 7, 4 }, flats[] = { 4, 7, 3, 6, 2, 5, 1 };
    const CGFloat shift = NSMinY([[paper superview] bounds]), width = NSWidth([self bounds]);
    
    for (int v = 0; v < sheet->voice_count; v++)
    {
        const SHEET_VOICE *voice = &sheet->voices[v];
        const CGFloat top = paper->tops[v] - shift;
        NSDictionary *style = [NSDictionary dictionaryWithObjectsAndKeys:[NSFont boldSystemFontOfSize:11], NSFontAttributeName,
                               rgb(scoreInk(voice->chip), 1), NSForegroundColorAttributeName, nil];
        NSString *name = scoreVoiceName(voice->chip, voice->number);
        const NSSize size = [name sizeWithAttributes:style];
        [name drawAtPoint:NSMakePoint(kNameW - 8 - size.width, round(top + 2 * kSpace - size.height / 2)) withAttributes:style];
        
        drawStaff(kNameW, width - kNameW, top);
        [rgb(kInk, 1) set];
        CGFloat x = kNameW + 6;
        drawGlyph(clefs[voice->clef], x, yOf(top, clefPlaces[voice->clef]), kSpace);
        x += 28;
        if (voice->clef != CLEF_DRUMS)
            for (int i = 0; i < abs(sheet->fifths); i++)
                drawGlyph(sheet->fifths > 0 ? GlyphSharp : GlyphFlat, x + i * 8,
                          yOf(top, (sheet->fifths > 0 ? sharps[i] : flats[i]) - (voice->clef >= CLEF_F ? 2 : 0)), kSpace);
        x += abs(sheet->fifths) * 8 + 5;
        const int digits[2] = { sheet->top, sheet->bottom };
        for (int i = 0; i < 2; i++)
        {
            const int n = digits[i];
            if (n >= 10) drawGlyph(GlyphDigit0 + n / 10, x - 5, yOf(top, i ? 2 : 6), kSpace);
            drawGlyph(GlyphDigit0 + n % 10, n >= 10 ? x + 5 : x, yOf(top, i ? 2 : 6), kSpace);
        }
    }
    [rgb(kInk, 1) set];
    const CGFloat a = paper->tops[0] - shift, b = paper->tops[sheet->voice_count - 1] - shift + 4 * kSpace + 1;
    bar(kNameW, a, 1.5, b - a);
    bar(kNameW - 5, a - 3, 3, b - a + 6);
    [rgb(kLine, 0.6) set];
    bar(width - 1, 0, 1, NSHeight([self bounds]));
}

@end
