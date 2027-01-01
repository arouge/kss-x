#import "trackerWindow.h"
#import "scorePrint.h"
#import "scoreView.h"
#import "midiFile.h"
#import "m3uParser.h"
#import "darkAlert.h"
#import "localized.h"
#include <math.h>

enum {
    kBack = 0x15181c, kPanel = 0x23272d, kDark = 0x0d0f12, kText = 0xf2f4f7, kSoft = 0xa9b0ba, kFaint = 0x69717c, kGreen = 0x3ddc84
};

// Les couleurs de la table de mixage, dans l'ordre de tracker.h
static const int kColors[] = { 0x3ddc84, 0x4fb7ff, 0xffc83d, 0xffc83d, 0xff7a59, 0xb48cff, 0xff6fb5 };

static const CGFloat kHeadH = 62, kNamesH = 24, kTimesW = 104, kRowH = 18, kPad = 12;
static const int kMostBytes = 6;        // dans une case, au départ. En l'élargissant, on en voit plus
static const CGFloat kLeast = 34;       // la largeur minimum d'une colonne

static NSColor *rgb(int hex, CGFloat alpha)
{
    return [NSColor colorWithCalibratedRed:((hex >> 16) & 255) / 255.0
                                     green:((hex >> 8) & 255) / 255.0
                                      blue:(hex & 255) / 255.0 alpha:alpha];
}

static NSDictionary *textStyle(NSFont *font, int color)
{
    NSMutableParagraphStyle *paragraph = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [paragraph setLineBreakMode:NSLineBreakByTruncatingTail];
    return [NSDictionary dictionaryWithObjectsAndKeys:font, NSFontAttributeName, rgb(color, 1), NSForegroundColorAttributeName,
            paragraph, NSParagraphStyleAttributeName, nil];
}

// Chaque lettre a la même largeur : les octets restent en colonnes
static NSFont *fixedFont(BOOL bold)
{
    static NSFont *fonts[2];
    if (fonts[bold] == nil)
    {
        NSFont *font = nil;
#ifdef __APPLE__
        font = [NSFont monospacedSystemFontOfSize:11 weight:bold ? NSFontWeightBold : NSFontWeightRegular];
#else
        font = [NSFont userFixedPitchFontOfSize:11];
#endif
        fonts[bold] = [font retain];
    }
    return fonts[bold];
}

// Les styles des cases, gardés : il y en a des centaines à dessiner à la fois
static NSDictionary *cellStyle(BOOL bold, int color)
{
    static NSMutableDictionary *kept;
    if (kept == nil) kept = [[NSMutableDictionary alloc] init];
    NSNumber *key = [NSNumber numberWithInt:color | (bold ? 1 << 24 : 0)];
    NSDictionary *style = [kept objectForKey:key];
    if (style == nil)
    {
        style = [NSDictionary dictionaryWithObjectsAndKeys:fixedFont(bold), NSFontAttributeName, rgb(color, 1), NSForegroundColorAttributeName, nil];
        [kept setObject:style forKey:key];
    }
    return style;
}

static CGFloat letterWidth(void)
{
    static CGFloat width;
    if (width == 0) width = [@"0000000000" sizeWithAttributes:cellStyle(NO, kText)].width / 10;
    return width;
}

static CGFloat textTop(CGFloat height) // pour centrer une ligne de texte
{
    static CGFloat tall;
    if (tall == 0) tall = [@"0" sizeWithAttributes:cellStyle(NO, kText)].height;
    return round((height - tall) / 2);
}

static NSString *timeOf(int frame, int rate)
{
    const int tenths = (int)((long long)frame * 10 / rate);
    return [NSString stringWithFormat:@"%d:%02d.%d", tenths / 600, tenths / 10 % 60, tenths % 10];
}

static NSString *noteText(const TRACK_NOTE *note, int chip)
{
    if (note->note == -1) return @"---";
    if (note->note == -2) return @"~~~"; // du bruit
    if (chip == TRACK_DRUMS)
    {
        // Dans l'ordre des bits de 0EH, du plus fort au plus faible
        static const char *drums[] = { "BD", "SD", "TM", "CY", "HH" };
        NSMutableArray *hit = [NSMutableArray array];
        for (int i = 0; i < 5; i++) if (note->note & 16 >> i) [hit addObject:[NSString stringWithUTF8String:drums[i]]];
        return [hit componentsJoinedByString:@" "];
    }
    static const char *letters[] = { "C-", "C#", "D-", "D#", "E-", "F-", "F#", "G-", "G#", "A-", "A#", "B-" };
    const int n = note->note;
    return n < 12 ? @"..." : [NSString stringWithFormat:@"%s%d", letters[n % 12], n / 12 - 1];
}

static NSString *placeText(const TRACK_NOTE *note)
{
    return note->bank < 0 ? [NSString stringWithFormat:@"%04X", note->adr] : [NSString stringWithFormat:@"%02X:%04X", note->bank, note->adr];
}

// ---------------------------------------------------------------------------
// Les corrections de la partition, retenues morceau par morceau
// ---------------------------------------------------------------------------
static const SHEET_CHOICE kGuess = { 0, 0, 0, 0, -1 };

static NSString *choiceKey(NSDictionary *track)
{
    return [NSString stringWithFormat:@"%@#%d", [[track objectForKey:@"fileLocation"] lastPathComponent], [[track objectForKey:@"trackNumber"] intValue]];
}

static BOOL isGuess(const SHEET_CHOICE *c) { return c->tempo <= 0 && c->finest == 0 && c->first < 0; }

static SHEET_CHOICE choiceOf(NSDictionary *track)
{
    SHEET_CHOICE c = kGuess;
    NSArray *kept = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:@"scoreChoices"] objectForKey:choiceKey(track)];
    if (![kept isKindOfClass:[NSArray class]] || [kept count] != 5) return c;
    c.tempo  = [[kept objectAtIndex:0] doubleValue];
    c.top    = [[kept objectAtIndex:1] intValue];
    c.bottom = [[kept objectAtIndex:2] intValue];
    c.finest = [[kept objectAtIndex:3] intValue];
    c.first  = [[kept objectAtIndex:4] intValue];
    const BOOL sane = c.tempo == 0 || (c.tempo >= 20 && c.tempo <= 600 && c.top > 0 && c.top <= 16 && (c.bottom == 4 || c.bottom == 8));
    return sane && c.finest >= 0 && c.finest <= QUARTER ? c : kGuess;
}

static void keepChoice(NSDictionary *track, const SHEET_CHOICE *c)
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:[defaults dictionaryForKey:@"scoreChoices"]];
    if (isGuess(c)) [all removeObjectForKey:choiceKey(track)];
    else [all setObject:[NSArray arrayWithObjects:[NSNumber numberWithDouble:c->tempo], [NSNumber numberWithInt:c->top], [NSNumber numberWithInt:c->bottom],
                         [NSNumber numberWithInt:c->finest], [NSNumber numberWithInt:c->first], nil] forKey:choiceKey(track)];
    [defaults setObject:all forKey:@"scoreChoices"];
}

// ---------------------------------------------------------------------------
// Une recherche, sur un fil à part. L'abandonner ne coûte rien.
// ---------------------------------------------------------------------------
@interface trackerJob : NSObject
{
    @public
    volatile int stop;
    TRACK_SONG *song;
    SHEET *sheet;
    int load, end, init, play, rate;
    NSString *file, *title;
    int number, seconds, length;    // length : ce que dit la liste, fondu compris
    int others[4], otherCount;
    SHEET_CHOICE choice;
}
+ (trackerJob *)jobFor:(NSDictionary *)track of:(NSArray *)list;
- (void)read;                       // le travail, sur n'importe quel fil
- (NSData *)midi;                   // nil : pas de partition
@end

@implementation trackerJob
- (void)dealloc
{
    SHEET_delete(sheet);
    TRACK_delete(song);
    [file release];
    [title release];
    [super dealloc];
}

+ (trackerJob *)jobFor:(NSDictionary *)track of:(NSArray *)list
{
    trackerJob *job = [[[trackerJob alloc] init] autorelease];
    const int listed = [[track objectForKey:@"trackDuration"] intValue];
    job->file = [[track objectForKey:@"fileLocation"] copy];
    job->title = [shownTitle([track objectForKey:@"trackTitle"]) copy];
    job->number = [[track objectForKey:@"trackNumber"] intValue];
    job->length = listed > 0 ? listed + [m3uParser fadeOfTrack:track duration:listed] : 0;
    job->choice = choiceOf(track);
    job->seconds = MIN(MAX(listed + 30, 180), 1200); // la boucle arrive en général bien avant
    
    // Les morceaux voisins, dans le même fichier : le programme qui les lit est le même
    const NSUInteger place = [list indexOfObjectIdenticalTo:track];
    for (NSUInteger away = 1; list && place != NSNotFound && away < 8 && job->otherCount < 4; away++)
        for (int way = 0; way < 2 && job->otherCount < 4; way++)
        {
            if (way ? place + away >= [list count] : place < away) continue;
            NSDictionary *near = [list objectAtIndex:way ? place + away : place - away];
            if ([[near objectForKey:@"fileLocation"] isEqual:job->file]) job->others[job->otherCount++] = [[near objectForKey:@"trackNumber"] intValue];
        }
    return job;
}

- (void)read
{
    KSS *kss = stop ? NULL : KSS_load_file((char *)[file UTF8String]);
    if (kss == NULL) return;
    rate = kss->pal_mode ? 50 : 60;
    load = kss->load_adr;
    end  = kss->load_adr + kss->load_len - 1;
    init = kss->init_adr;
    play = kss->play_adr;
    song = TRACK_read(kss, number, seconds * rate, others, otherCount, &stop);
    KSS_delete(kss);
    if (song && !stop) sheet = SHEET_new(song, rate, &choice);
}

- (NSData *)midi
{
    uint32_t size = 0;
    uint8_t *bytes = song && sheet ? MIDI_write(song, sheet, rate, length * rate, [title length] ? [title UTF8String] : "", &size) : NULL;
    return bytes ? [NSData dataWithBytesNoCopy:bytes length:size freeWhenDone:YES] : nil;
}

@end

// ---------------------------------------------------------------------------
// La partition, prête à dessiner : une ligne par instant où une voix fait quelque chose
// ---------------------------------------------------------------------------
@interface NSObject (trackerZoomWindow)
- (void)pinch:(NSView *)view by:(CGFloat)factor;
@end

@interface trackerGrid : NSView
{
    @public
    trackerJob *data;           // nil : rien à montrer
    int   rows, *frames;        // l'image de chaque ligne
    int   playing;              // la ligne en cours, -1 : aucune
    CGFloat left[80], widths[80]; // les colonnes
    CGFloat total;
    int   notes[80], places[80], bytes[80]; // en lettres : la note, l'adresse ; et combien d'octets au plus
    BOOL  details;              // durée, adresse et octets
    NSString *message;          // à la place de la partition
}
- (void)show:(trackerJob *)job;
- (void)say:(NSString *)text;
- (int)rowAtFrame:(int)frame;
- (void)measure;
- (CGFloat)naturalWidth:(int)v;
- (void)setWidth:(CGFloat)width of:(int)v; // 0 : celle d'origine
@end

@implementation trackerGrid

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (void)print:(id)sender { [NSApp sendAction:@selector(printScore) to:[[self window] delegate] from:self]; }
#ifdef __APPLE__
- (void)magnifyWithEvent:(NSEvent *)event { [(id)[[self window] delegate] pinch:self by:1 + [event magnification]]; }
#endif

- (void)dealloc
{
    [data release];
    [message release];
    free(frames);
    [super dealloc];
}

- (void)say:(NSString *)text
{
    [text retain];
    [message release];
    message = text;
    [self setNeedsDisplay:YES];
}

static int byNumber(const void *a, const void *b) { return *(const int *)a - *(const int *)b; }

- (void)show:(trackerJob *)job
{
    [job retain];
    [data release];
    data = job;
    free(frames);
    frames = NULL;
    rows = 0;
    playing = -1;
    total = 0;
    const TRACK_SONG *song = data ? data->song : NULL;
    if (song && song->note_count && (frames = malloc(song->note_count * sizeof(int))))
    {
        for (int i = 0; i < song->note_count; i++) frames[i] = song->notes[i].frame;
        qsort(frames, song->note_count, sizeof(int), byNumber);
        for (int i = 0; i < song->note_count; i++) if (i == 0 || frames[i] != frames[i - 1]) frames[rows++] = frames[i];
        
        for (int v = 0; v < song->voice_count; v++)
        {
            const TRACK_VOICE *voice = &song->voices[v];
            notes[v] = 3, places[v] = 4, bytes[v] = 1;
            for (int i = voice->first; i < voice->first + voice->count; i++)
            {
                bytes[v] = MAX(bytes[v], song->notes[i].count);
                if (song->notes[i].bank >= 0) places[v] = 7;
                if (voice->chip == TRACK_DRUMS) notes[v] = MAX(notes[v], (int)[noteText(&song->notes[i], voice->chip) length]);
            }
        }
    }
    [self measure];
}

#pragma mark Les colonnes

// Les largeurs choisies à la main, retenues voie par voie. Avec et sans les détails, ce n'est pas la même
- (NSString *)widthKey:(int)v
{
    const TRACK_VOICE *voice = &data->song->voices[v];
    return [scoreVoiceName(voice->chip, voice->number) stringByAppendingString:details ? @"+" : @""];
}

- (CGFloat)naturalWidth:(int)v
{
    const int letters = notes[v] + 3 + (details ? 5 + places[v] + 2 + MIN(kMostBytes, bytes[v]) * 3 : 0);
    return ceil(kPad * 2 + letters * letterWidth());
}

- (void)measure
{
    NSDictionary *chosen = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"trackerWidths"];
    total = 0;
    for (int v = 0; rows && v < data->song->voice_count; v++)
    {
        const CGFloat width = [[chosen objectForKey:[self widthKey:v]] doubleValue];
        left[v] = total;
        widths[v] = width >= kLeast ? width : [self naturalWidth:v];
        total += widths[v];
    }
    [self setNeedsDisplay:YES];
}

- (void)setWidth:(CGFloat)width of:(int)v
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *chosen = [NSMutableDictionary dictionaryWithDictionary:[defaults dictionaryForKey:@"trackerWidths"]];
    if (width > 0) [chosen setObject:[NSNumber numberWithDouble:round(MAX(kLeast, MIN(900, width)))] forKey:[self widthKey:v]];
    else [chosen removeObjectForKey:[self widthKey:v]];
    [defaults setObject:chosen forKey:@"trackerWidths"];
    [self measure];
}

- (int)rowAtFrame:(int)frame
{
    int low = 0, high = rows; // la dernière ligne qui a déjà commencé
    if (rows == 0 || frame < frames[0]) return -1;
    while (high - low > 1)
    {
        const int middle = (low + high) / 2;
        if (frames[middle] <= frame) low = middle;
        else high = middle;
    }
    return low;
}

static void draw(NSString *text, CGFloat x, CGFloat y, BOOL bold, int color)
{
    [text drawAtPoint:NSMakePoint(x, y + textTop(kRowH)) withAttributes:cellStyle(bold, color)];
}

- (void)setFrameSize:(NSSize)size
{
    [super setFrameSize:size];
    [self removeAllToolTips];
    [self addToolTipRect:[self bounds] owner:self userData:NULL];
}

// La commande entière, quand la case n'a pas la place
- (NSString *)view:(NSView *)view stringForToolTip:(NSToolTipTag)tag point:(NSPoint)where userData:(void *)userData
{
    const int line = (int)(where.y / kRowH);
    if (line < 0 || line >= rows) return nil;
    const TRACK_SONG *song = data->song;
    for (int v = 0; v < song->voice_count; v++)
    {
        if (where.x < left[v] || where.x >= left[v] + widths[v]) continue;
        for (int i = song->voices[v].first; i < song->voices[v].first + song->voices[v].count; i++)
        {
            const TRACK_NOTE *note = &song->notes[i];
            if (note->frame != frames[line]) continue;
            if (note->count <= [self bytesIn:v]) return nil;
            NSMutableString *text = [NSMutableString stringWithFormat:@"%@ : ", placeText(note)];
            for (int b = 0; b < note->count; b++) [text appendFormat:@" %02X", note->bytes[b]];
            return text;
        }
    }
    return nil;
}

// Combien d'octets tiennent dans la case
- (int)bytesIn:(int)v
{
    const CGFloat used = kPad * 2 + (notes[v] + 3 + 5 + places[v] + 2) * letterWidth();
    return details ? MAX(0, MIN(TRACK_BYTES, (int)((widths[v] - used + 1) / (3 * letterWidth())))) : 0;
}

- (void)drawNote:(const TRACK_NOTE *)note voice:(int)v y:(CGFloat)y lit:(BOOL)lit
{
    const TRACK_VOICE *voice = &data->song->voices[v];
    const int color = kColors[voice->chip], room = [self bytesIn:v];
    const CGFloat letter = letterWidth();
    const BOOL tight = widths[v] < kPad * 2 + (notes[v] + 3 + (details ? 5 + places[v] + 2 : 0)) * letter;
    if (tight) // une colonne étroite coupe ce qui dépasse
    {
        [NSGraphicsContext saveGraphicsState];
        [NSBezierPath clipRect:NSMakeRect(left[v], y, widths[v] - 3, kRowH)];
    }
    CGFloat x = left[v] + kPad;
    draw(noteText(note, voice->chip), x, y, lit, note->note == -1 ? kFaint : lit ? color : kText);
    x += (notes[v] + 3) * letter;
    if (note->note != -1)
    {
        NSString *volume = note->volume > 15 ? @"~" : [NSString stringWithFormat:@"%d", note->volume]; // ~ : l'enveloppe du PSG
        draw(volume, x - [volume length] * letter, y, NO, lit ? color : kSoft);
    }
    if (details)
    {
        NSString *length = [NSString stringWithFormat:@"%d", note->length];
        x += 5 * letter;
        draw(length, x - [length length] * letter, y, NO, kFaint);
        x += (places[v] + 1) * letter;
        if (note->count) // sinon, on l'entend, mais son octet n'a pas été retrouvé
        {
            NSString *place = placeText(note);
            draw(place, x - [place length] * letter, y, NO, kFaint);
        }
        x += letter;
        // Une commande trop longue : la note reste visible, avec ce qui la précède
        const int own = note->adr - note->from, skip = note->count <= room ? 0 : MIN(note->count - room, MAX(0, own - room + 1));
        if (skip && room) draw(@"<", x - letter, y, NO, kSoft);
        if (note->count - skip > room && room) draw(@">", x + room * 3 * letter - letter, y, NO, kSoft);
        for (int i = skip; i < note->count && i < skip + room; i++, x += letter * 3)
        {
            // L'octet de la note, dans la couleur de la puce ; les autres sont lus avec lui
            draw([NSString stringWithFormat:@"%02X", note->bytes[i]], x, y, NO, i == own ? color : kSoft);
        }
    }
    if (tight) [NSGraphicsContext restoreGraphicsState];
}

- (void)drawRect:(NSRect)dirty
{
    [rgb(kPanel, 1) set];
    NSRectFill(dirty);
    const TRACK_SONG *song = data ? data->song : NULL;
    const NSRect seen = [self visibleRect];
    if (rows == 0)
    {
        [message drawInRect:NSInsetRect(seen, 24, 24) withAttributes:textStyle([NSFont systemFontOfSize:13], kSoft)];
        return;
    }
    
    const int first = MAX(0, (int)(NSMinY(dirty) / kRowH)), last = MIN(rows - 1, (int)(NSMaxY(dirty) / kRowH));
    for (int i = first; i <= last; i++)
        if (i == playing || (i & 1))
        {
            [(i == playing ? rgb(kGreen, 0.18) : rgb(0xffffff, 0.025)) set];
            NSRectFillUsingOperation(NSMakeRect(NSMinX(dirty), i * kRowH, NSWidth(dirty), kRowH), NSCompositingOperationSourceOver);
        }
    
    for (int v = 0; v < song->voice_count; v++)
    {
        if (left[v] > NSMaxX(dirty) || left[v] + widths[v] < NSMinX(dirty)) continue;
        const TRACK_VOICE *voice = &song->voices[v];
        const TRACK_NOTE *list = &song->notes[voice->first];
        [rgb(kBack, 1) set];
        NSRectFill(NSMakeRect(left[v] + widths[v] - 1, NSMinY(dirty), 1, NSHeight(dirty)));
        
        // La note déjà commencée en haut de l'image
        int n = 0, high = voice->count;
        while (high - n > 1)
        {
            const int middle = (n + high) / 2;
            if (first < rows && list[middle].frame <= frames[first]) n = middle;
            else high = middle;
        }
        const int now = playing >= 0 ? frames[playing] : -1;
        for (int i = first; i <= last; i++)
        {
            while (n + 1 < voice->count && list[n + 1].frame <= frames[i]) n++;
            const TRACK_NOTE *note = &list[n];
            if (note->frame > frames[i]) continue;
            const BOOL lit = now >= note->frame && now < note->frame + note->length;
            // Un trait suit la note tant qu'on l'entend
            if (note->note != -1 && frames[i] < note->frame + note->held)
            {
                [rgb(kColors[voice->chip], lit ? 0.9 : 0.35) set];
                NSRectFillUsingOperation(NSMakeRect(left[v] + 3, i * kRowH + (note->frame == frames[i] ? 3 : 0), 2, kRowH - (note->frame == frames[i] ? 3 : 0)),
                                         NSCompositingOperationSourceOver);
            }
            if (note->frame == frames[i]) [self drawNote:note voice:v y:i * kRowH lit:lit];
        }
    }
    
    // Et après ?
    const CGFloat end = rows * kRowH;
    if (NSMaxY(dirty) > end)
    {
        NSString *text = song->loop < 0 ? L(@"The score was read up to here.")
                       : song->frames - song->loop < data->rate / 2 ? L(@"End of the song.")
                       : [NSString stringWithFormat:L(@"The song goes back to %@."), timeOf(song->loop, data->rate)];
        [text drawAtPoint:NSMakePoint(NSMinX(seen) + kPad, end + 9) withAttributes:textStyle([NSFont systemFontOfSize:12], kSoft)];
    }
}

@end

// ---------------------------------------------------------------------------
// Les deux bords qui ne bougent pas : les voix en haut, le temps à gauche
// ---------------------------------------------------------------------------
@interface trackerNames : NSView { @public trackerGrid *grid; }
@end

@implementation trackerNames

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

- (CGFloat)shift { return kTimesW - NSMinX([[grid superview] bounds]); }

- (void)drawRect:(NSRect)dirty
{
    [rgb(kDark, 1) set];
    NSRectFill([self bounds]);
    if (grid->rows == 0) return;
    const TRACK_SONG *song = grid->data->song;
    const CGFloat shift = [self shift], top = textTop(kNamesH);
    for (int v = 0; v < song->voice_count; v++)
    {
        const CGFloat x = shift + grid->left[v];
        NSRect column = NSIntersectionRect(NSMakeRect(x, 0, grid->widths[v], kNamesH), NSMakeRect(kTimesW, 0, NSWidth([self bounds]) - kTimesW, kNamesH));
        if (NSIsEmptyRect(column)) continue;
        [NSGraphicsContext saveGraphicsState];
        [NSBezierPath clipRect:column];
        [scoreVoiceName(song->voices[v].chip, song->voices[v].number) drawAtPoint:NSMakePoint(x + kPad, top)
                                                                 withAttributes:cellStyle(YES, kColors[song->voices[v].chip])];
        [rgb(0xffffff, 0.18) set]; // la poignée
        NSRectFillUsingOperation(NSMakeRect(x + grid->widths[v] - 2, 5, 2, kNamesH - 10), NSCompositingOperationSourceOver);
        [NSGraphicsContext restoreGraphicsState];
    }
}

// Le bord droit d'une colonne se tire. Un double-clic lui rend sa largeur d'origine
- (int)edgeAt:(CGFloat)x
{
    if (grid->rows == 0 || x < kTimesW) return -1;
    for (int v = grid->data->song->voice_count - 1; v >= 0; v--)
        if (fabs([self shift] + grid->left[v] + grid->widths[v] - 1 - x) < 5) return v;
    return -1;
}

- (void)resetCursorRects
{
    for (int v = 0; grid->rows && v < grid->data->song->voice_count; v++)
    {
        const CGFloat x = [self shift] + grid->left[v] + grid->widths[v] - 1;
        if (x >= kTimesW && x < NSWidth([self bounds])) [self addCursorRect:NSMakeRect(x - 4, 0, 9, kNamesH) cursor:[NSCursor resizeLeftRightCursor]];
    }
}

- (void)mouseDown:(NSEvent *)event
{
    const CGFloat start = [self convertPoint:[event locationInWindow] fromView:nil].x;
    const int v = [self edgeAt:start];
    if (v < 0) return;
    if ([event clickCount] == 2)
    {
        [grid setWidth:0 of:v];
        [NSApp sendAction:@selector(columnsChanged) to:[[self window] delegate] from:self];
        return;
    }
    const CGFloat width = grid->widths[v];
    for (;;)
    {
        NSEvent *next = [[self window] nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp];
        if ([next type] == NSEventTypeLeftMouseUp) return;
        [grid setWidth:MAX(kLeast, width + [self convertPoint:[next locationInWindow] fromView:nil].x - start) of:v];
        [NSApp sendAction:@selector(columnsChanged) to:[[self window] delegate] from:self];
    }
}

@end

@interface trackerTimes : NSView { @public trackerGrid *grid; }
@end

@implementation trackerTimes

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }

- (void)drawRect:(NSRect)dirty
{
    [rgb(kDark, 1) set];
    NSRectFill([self bounds]);
    const CGFloat shift = NSMinY([[grid superview] bounds]), right = kTimesW - 10;
    const int first = MAX(0, (int)(shift / kRowH)), last = MIN(grid->rows - 1, (int)((shift + NSHeight([self bounds])) / kRowH));
    for (int i = first; i <= last; i++)
    {
        const CGFloat y = i * kRowH - shift;
        const BOOL now = i == grid->playing;
        NSString *frame = [NSString stringWithFormat:@"%d", grid->frames[i]];
        draw(timeOf(grid->frames[i], grid->data->rate), 8, y, now, now ? kGreen : kSoft);
        draw(frame, right - [frame length] * letterWidth(), y, NO, now ? kGreen : kFaint);
    }
}

@end

// ---------------------------------------------------------------------------
// En haut : le morceau, ce que dit l'en-tête de son fichier, et les boutons
// ---------------------------------------------------------------------------
enum { ButtonTracker, ButtonScore, ButtonDetails, ButtonMidi, ButtonBoth, ButtonPrint, ButtonZoom, ButtonSlower, ButtonTempo, ButtonFaster, ButtonMeter, ButtonFinest, ButtonAuto, ButtonCount };

@interface NSObject (trackerHeadWindow)
- (NSMenu *)meterMenu;
- (NSMenu *)finestMenu;
- (NSMenu *)zoomMenu;
- (void)zoomIn;
- (void)zoomOut;
- (void)zoomNone;
- (void)writeTempo:(double)tempo;
- (void)addTempo:(int)more;
@end

@interface trackerHead : NSView
{
    @public
    NSString *title, *file, *facts;
    NSString *tempo, *meter, *finest;   // ce que disent les réglages de la partition. meter vide : pas de partition, tempo dit pourquoi
    NSTextField *field;                 // le tempo, pendant qu'on l'écrit
    BOOL lit[ButtonCount];
    BOOL withGrid, withSheet; // ce que la fenêtre montre : le tracker, la partition, ou les deux
    int  down;              // le bouton enfoncé, plus un
    CGFloat turned;         // la molette, entre deux crans
}
@end

@interface trackerHead ()
- (void)editTempo;
- (void)endTempo:(BOOL)accept;
@end

@implementation trackerHead

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

- (void)dealloc
{
    [title release];
    [file release];
    [facts release];
    [tempo release];
    [meter release];
    [finest release];
    [super dealloc];
}

- (NSString *)buttonTitle:(int)button
{
    switch (button)
    {
        case ButtonTracker: return L(@"TRACKER");
        case ButtonScore:   return L(@"SCORE");
        case ButtonDetails: return L(@"DETAILS");
        case ButtonMidi:    return @"MIDI…";
        case ButtonPrint:   return [L(@"Print…") uppercaseString];
        case ButtonBoth: case ButtonZoom: return @""; // des dessins
        case ButtonSlower:  return @"\u2212";
        case ButtonFaster:  return @"+";
        case ButtonTempo:   return tempo ? tempo : @"";
        case ButtonMeter:   return meter ? meter : @"";
        case ButtonFinest:  return finest ? finest : @"";
        default:            return L(@"AUTO");
    }
}

- (NSFont *)buttonFont:(int)button { return [NSFont boldSystemFontOfSize:button >= ButtonSlower && button < ButtonAuto ? 12 : 10]; }

// À droite, les vues ; à gauche, les réglages de la partition. DETAILS ne concerne que le tracker
- (NSRect)buttonRect:(int)button
{
    if (button >= ButtonSlower)
    {
        if (!withSheet || [meter length] == 0) return NSZeroRect;
        CGFloat x = 14;
        for (int i = ButtonSlower; i < ButtonCount; i++)
        {
            const CGFloat width = ceil([[self buttonTitle:i] sizeWithAttributes:textStyle([self buttonFont:i], kText)].width) + (i == ButtonSlower || i == ButtonFaster ? 14 : 18);
            if (i == button) return NSMakeRect(x, 33, width, 22);
            x += width + (i == ButtonSlower || i == ButtonTempo ? 1 : 10);
        }
        return NSZeroRect;
    }
    if (button == ButtonZoom) return NSMakeRect(NSWidth([self bounds]) - 14 - 28, 7, 28, 20); // en haut, à côté du fichier
    static const int order[] = { ButtonMidi, ButtonPrint, ButtonScore, ButtonBoth, ButtonTracker, ButtonDetails };
    CGFloat x = NSWidth([self bounds]) - 14;
    for (int i = 0; i < 6; i++)
    {
        if ((order[i] == ButtonPrint && !withSheet) || (order[i] == ButtonDetails && !withGrid))
        {
            if (order[i] == button) return NSZeroRect;
            continue;
        }
        const CGFloat width = order[i] == ButtonBoth ? 28 : ceil([[self buttonTitle:order[i]] sizeWithAttributes:textStyle([self buttonFont:order[i]], kText)].width) + 20;
        x -= width;
        if (order[i] == button) return NSMakeRect(x, 33, width, 22);
        x -= order[i] == ButtonScore || order[i] == ButtonBoth ? 1 : order[i] == ButtonMidi && withSheet ? 6 : 14;
    }
    return NSZeroRect;
}

// Une fenêtre en deux moitiés : le tracker et la partition côte à côte
- (void)drawZoom:(NSRect)r
{
    [rgb(kSoft, 1) set];
    NSBezierPath *path = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMidX(r) - 6, NSMidY(r) - 6, 8.5, 8.5)];
    [path moveToPoint:NSMakePoint(NSMidX(r) + 1.6, NSMidY(r) + 1.6)];
    [path lineToPoint:NSMakePoint(NSMidX(r) + 5.8, NSMidY(r) + 5.8)];
    [path setLineWidth:1.6];
    [path setLineCapStyle:NSLineCapStyleRound];
    [path stroke];
}

- (void)drawBoth:(NSRect)r
{
    [(lit[ButtonBoth] ? rgb(kGreen, 1) : rgb(kSoft, 1)) set];
    const NSRect box = NSMakeRect(round(NSMidX(r)) - 7.25, round(NSMidY(r)) - 5.25, 14.5, 10.5);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:box xRadius:2 yRadius:2];
    [path setLineWidth:1.5];
    [path stroke];
    NSRectFill(NSMakeRect(NSMinX(box), NSMinY(box), 6, NSHeight(box)));
}

- (void)drawRect:(NSRect)dirty
{
    [rgb(kBack, 1) set];
    NSRectFill([self bounds]);
    const CGFloat width = NSWidth([self bounds]) - 28 - 38;
    NSDictionary *soft = textStyle([NSFont systemFontOfSize:11], kSoft);
    NSMutableDictionary *bold = [NSMutableDictionary dictionaryWithDictionary:textStyle([NSFont boldSystemFontOfSize:14], kText)];
    NSMutableParagraphStyle *middle = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [middle setLineBreakMode:NSLineBreakByTruncatingMiddle]; // le nom du morceau est souvent à la fin
    [bold setObject:middle forKey:NSParagraphStyleAttributeName];
    CGFloat fileW = MIN(ceil([file sizeWithAttributes:soft].width) + 2, width / 2);
    if (width < 480 && fileW + 12 + [title sizeWithAttributes:bold].width > width) fileW = -12; // pas la place des deux : le titre passe avant
    [title drawInRect:NSMakeRect(14, 9, width - fileW - 12, 20) withAttributes:bold];
    if (fileW > 0) [file drawInRect:NSMakeRect(14 + width - fileW, 12, fileW, 16) withAttributes:soft];
    
    CGFloat limit = NSWidth([self bounds]);
    for (int i = 0; i < ButtonCount; i++)
    {
        const NSRect r = [self buttonRect:i];
        if (NSIsEmptyRect(r)) continue;
        if (i < ButtonZoom) limit = MIN(limit, NSMinX(r));
        if (field && i == ButtonTempo) continue;
        [(down == i + 1 ? rgb(0x4a525e, 1) : lit[i] ? rgb(kGreen, 0.22) : i == ButtonTempo ? rgb(kDark, 1) : rgb(0x31363e, 1)) set];
        [[NSBezierPath bezierPathWithRoundedRect:r xRadius:5 yRadius:5] fill];
        if (i == ButtonTempo) // un creux avec un cadre : on peut y écrire
        {
            [rgb(kGreen, 0.45) set];
            [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5) xRadius:4.5 yRadius:4.5] stroke];
        }
        NSDictionary *style = textStyle([self buttonFont:i], lit[i] || (i >= ButtonTempo && i < ButtonAuto) ? kGreen : kSoft);
        if (i == ButtonBoth) { [self drawBoth:r]; continue; }
        if (i == ButtonZoom) { [self drawZoom:r]; continue; }
        const NSSize size = [[self buttonTitle:i] sizeWithAttributes:style];
        [[self buttonTitle:i] drawAtPoint:NSMakePoint(NSMidX(r) - size.width / 2, NSMidY(r) - size.height / 2) withAttributes:style];
    }
    const NSRect line = NSMakeRect(14, 36, limit - 28, 18);
    if (withSheet && [meter length] == 0) [tempo drawInRect:line withAttributes:textStyle([NSFont systemFontOfSize:12], kGreen)];
    else if (lit[ButtonDetails] && !withSheet) [facts drawInRect:line withAttributes:textStyle(fixedFont(NO), kGreen)];
}

// La largeur qu'il faut aux boutons, et à l'adresse des données quand elle s'affiche. Le titre, lui, peut être coupé
- (CGFloat)wanted
{
    const CGFloat buttons = NSWidth([self bounds]) - NSMinX([self buttonRect:withGrid ? ButtonDetails : ButtonTracker]);
    if (withSheet) return ceil(MAX(700, buttons + ([meter length] ? NSMaxX([self buttonRect:ButtonAuto]) : 330) + 20));
    return ceil(lit[ButtonDetails] ? buttons + [facts sizeWithAttributes:textStyle(fixedFont(NO), kGreen)].width + 46 : buttons + 14);
}

// Le titre et le fichier en entier, au survol
- (void)setFrameSize:(NSSize)size
{
    [super setFrameSize:size];
    [self removeAllToolTips];
    [self addToolTipRect:NSMakeRect(0, 0, size.width - 46, 32) owner:self userData:NULL];
    [self addToolTipRect:NSMakeRect(0, 33, size.width, 22) owner:self userData:NULL];
}

- (NSString *)view:(NSView *)view stringForToolTip:(NSToolTipTag)tag point:(NSPoint)where userData:(void *)userData
{
    if (where.y > 32) return NSPointInRect(where, [self buttonRect:ButtonBoth]) ? L(@"Tracker and score") : nil;
    return title ? [NSString stringWithFormat:@"%@\n%@", title, file ? file : @""] : nil;
}

- (void)resetCursorRects
{
    const NSRect r = [self buttonRect:ButtonTempo];
    if (!NSIsEmptyRect(r)) [self addCursorRect:r cursor:[NSCursor IBeamCursor]];
}

- (int)buttonAt:(NSEvent *)event
{
    const NSPoint where = [self convertPoint:[event locationInWindow] fromView:nil];
    for (int i = 0; i < ButtonCount; i++) if (NSPointInRect(where, [self buttonRect:i])) return i;
    return -1;
}

- (void)mouseDown:(NSEvent *)event
{
    down = [self buttonAt:event] + 1;
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event
{
    const int button = down - 1;
    down = 0;
    [self setNeedsDisplay:YES];
    if (button < 0 || button != [self buttonAt:event]) return;
    id window = [[self window] delegate];
    if (button == ButtonTempo) { [self editTempo]; return; }
    if (button == ButtonMeter || button == ButtonFinest || button == ButtonZoom)
    {
        NSMenu *menu = button == ButtonMeter ? [window meterMenu] : button == ButtonZoom ? [window zoomMenu] : [window finestMenu];
        [NSMenu popUpContextMenu:menu withEvent:event forView:self];
        return;
    }
    SEL actions[ButtonCount] = { @selector(showTracker), @selector(showScore), @selector(toggleDetails), @selector(saveMidi), @selector(showBoth), @selector(printScore), NULL, @selector(slower), NULL, @selector(faster), NULL, NULL, @selector(guessAgain) };
    [NSApp sendAction:actions[button] to:window from:self];
}

// Cmd +, Cmd - et Cmd 0
- (BOOL)performKeyEquivalent:(NSEvent *)event
{
    const NSUInteger flags = [event modifierFlags] & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption);
    NSString *keys = [event charactersIgnoringModifiers];
    const unichar key = [keys length] ? [keys characterAtIndex:0] : 0;
    id window = [[self window] delegate];
    if (flags != NSEventModifierFlagCommand) return [super performKeyEquivalent:event];
    if (key == '+' || key == '=') [window zoomIn]; // = : la même touche que + sur beaucoup de claviers
    else if (key == '-') [window zoomOut];
    else if (key == '0') [window zoomNone];
    else return [super performKeyEquivalent:event];
    return YES;
}

// Un clic sur le tempo : on l'écrit à la place. Entrée valide, Échap renonce
- (void)editTempo
{
    if (field) return;
    const NSRect r = NSInsetRect([self buttonRect:ButtonTempo], -2, 0);
    field = [[NSTextField alloc] initWithFrame:NSMakeRect(NSMinX(r), NSMinY(r), MAX(64, NSWidth(r)), NSHeight(r))];
    NSRange equal = [tempo rangeOfString:@" " options:NSBackwardsSearch];
    [field setStringValue:equal.location == NSNotFound ? @"" : [tempo substringFromIndex:NSMaxRange(equal)]];
    [field setFont:[NSFont boldSystemFontOfSize:12]];
    [field setAlignment:NSTextAlignmentCenter];
    [field setFocusRingType:NSFocusRingTypeNone];
    [self addSubview:field];
    // selectText: met déjà le champ au clavier. Appelé sur un champ qui l'a, il termine la saisie : d'où le délégué en dernier
    [field selectText:nil];
    [field setDelegate:(id)self];
    [self setNeedsDisplay:YES];
}

- (void)endTempo:(BOOL)accept
{
    if (field == nil) return;
    NSTextField *old = field;
    NSString *text = [[[old stringValue] copy] autorelease];
    field = nil;
    [old setDelegate:nil];
    [old removeFromSuperview];
    [old autorelease];
    [self setNeedsDisplay:YES];
    if (accept) [(id)[[self window] delegate] writeTempo:[[text stringByReplacingOccurrencesOfString:@"," withString:@"."] doubleValue]];
}

- (void)controlTextDidEndEditing:(NSNotification *)notification { [self endTempo:YES]; }

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command
{
    if (command == @selector(cancelOperation:)) { [self endTempo:NO]; return YES; }
    if (command == @selector(moveUp:) || command == @selector(moveDown:)) // les flèches : un de plus, un de moins
    {
        const double now = [[[textView string] stringByReplacingOccurrencesOfString:@"," withString:@"."] doubleValue];
        [textView setString:[NSString stringWithFormat:@"%.0f", MAX(20, MIN(400, command == @selector(moveUp:) ? floor(now + 1) : ceil(now - 1)))]];
        [textView selectAll:nil];
        return YES;
    }
    return NO;
}

// La molette sur le tempo : un par un
- (void)scrollWheel:(NSEvent *)event
{
    const NSPoint where = [self convertPoint:[event locationInWindow] fromView:nil];
    if (field || !NSPointInRect(where, [self buttonRect:ButtonTempo])) { [super scrollWheel:event]; return; }
    CGFloat move = [event deltaY];
#ifdef __APPLE__
    if ([event hasPreciseScrollingDeltas]) move = [event scrollingDeltaY] / 12; // un trackpad avance par petits bouts
    if ([event isDirectionInvertedFromDevice]) move = -move;
#endif
    turned += move;
    const int whole = (int)turned;
    if (whole == 0) return;
    turned -= whole;
    [(id)[[self window] delegate] addTempo:MAX(-5, MIN(5, whole))];
}

@end

// ---------------------------------------------------------------------------
// Entre le tracker et la partition : une barre à tirer. Un double-clic redonne au tracker la place de ses colonnes
// ---------------------------------------------------------------------------
static const CGFloat kSplitW = 7;

@interface trackerSplit : NSView
@end

@interface NSObject (trackerSplitWindow)
- (void)splitAt:(CGFloat)x;
@end

@implementation trackerSplit

- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (void)resetCursorRects { [self addCursorRect:[self bounds] cursor:[NSCursor resizeLeftRightCursor]]; }

- (void)drawRect:(NSRect)dirty
{
    [rgb(kDark, 1) set];
    NSRectFill([self bounds]);
    [rgb(0x4a525e, 1) set];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(2, round(NSMidY([self bounds])) - 18, 3, 36) xRadius:1.5 yRadius:1.5] fill];
}

- (void)mouseDown:(NSEvent *)event
{
    id window = [[self window] delegate];
    if ([event clickCount] == 2) { [window splitAt:0]; return; }
    const CGFloat grip = [self convertPoint:[event locationInWindow] fromView:nil].x;
    while ([(event = [[self window] nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp]) type] != NSEventTypeLeftMouseUp)
        [window splitAt:MAX(1, [[self superview] convertPoint:[event locationInWindow] fromView:nil].x - grip)];
}

@end

// ---------------------------------------------------------------------------
// Une recherche à la fois
static dispatch_queue_t workQueue(void)
{
    static dispatch_queue_t queue;
    if (queue == NULL) queue = dispatch_queue_create("org.city-hunter.kss.tracker", DISPATCH_QUEUE_SERIAL);
    return queue;
}

static kssObject *trackerEngine;
static trackerWindow *shared;

@interface trackerWindow (menus)
- (NSMenuItem *)add:(NSString *)title to:(NSMenu *)menu action:(SEL)action tag:(int)tag on:(BOOL)on;
@end

@implementation trackerWindow

+ (void)installWithEngine:(kssObject *)engine { trackerEngine = engine; }

+ (BOOL)canShow:(NSDictionary *)track { return track && ![m3uParser isVgm:[track objectForKey:@"fileLocation"]]; }

+ (void)show:(NSDictionary *)track of:(NSArray *)list asScore:(BOOL)asScore
{
    if (![self canShow:track]) return;
    if (shared == nil) shared = [[trackerWindow alloc] init];
    [shared showWindow:nil];
    [shared setAsScore:asScore];
    shared->following = NO;
    [shared read:track of:list];
}

static BOOL isSame(NSDictionary *a, NSDictionary *b)
{
    return [[a objectForKey:@"fileLocation"] isEqual:[b objectForKey:@"fileLocation"]] &&
           [[a objectForKey:@"trackNumber"] intValue] == [[b objectForKey:@"trackNumber"] intValue];
}

+ (void)songStarted:(NSDictionary *)track of:(NSArray *)list
{
    if (![[shared window] isVisible] || isSame(track, shared->shown)) return;
    if (!shared->following || ![self canShow:track]) return; // il montre un autre morceau, qu'on a choisi : on n'y touche pas
    [shared read:track of:list];
}

- (id)init
{
    NSWindow *window = [[[NSWindow alloc] initWithContentRect:NSMakeRect(240, 160, 980, 620)
                                                    styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                              NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
                                                      backing:NSBackingStoreBuffered defer:YES] autorelease];
    self = [super initWithWindow:window];
    if (self == nil) return nil;
    row = -1;
    [self setShouldCascadeWindows:NO];
    [window setTitle:L(@"Tracker")];
    [window setReleasedWhenClosed:NO];
    [window setMinSize:NSMakeSize(280, 260)];
    [window setBackgroundColor:rgb(kBack, 1)];
    [window setDelegate:self];
#ifdef __APPLE__
    [window setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]];
    [window setTitlebarAppearsTransparent:YES];
#endif
    NSView *back = [window contentView];
    const NSSize size = [back frame].size; // ici, y monte
    const CGFloat gridH = size.height - kHeadH - kNamesH;
    
    head = [[[trackerHead alloc] initWithFrame:NSMakeRect(0, size.height - kHeadH, size.width, kHeadH)] autorelease];
    [head setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    names = [[[trackerNames alloc] initWithFrame:NSMakeRect(0, gridH, size.width, kNamesH)] autorelease];
    [names setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    times = [[[trackerTimes alloc] initWithFrame:NSMakeRect(0, 0, kTimesW, gridH)] autorelease];
    [times setAutoresizingMask:NSViewHeightSizable];
    
    scroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(kTimesW, 0, size.width - kTimesW, gridH)] autorelease];
    [scroll setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [scroll setHasVerticalScroller:YES];
    [scroll setHasHorizontalScroller:YES];
    [scroll setAutohidesScrollers:YES];
    [scroll setBorderType:NSNoBorder];
    [scroll setDrawsBackground:YES];
    [scroll setBackgroundColor:rgb(kPanel, 1)];
    [scroll setVerticalLineScroll:kRowH];
    grid = [[[trackerGrid alloc] initWithFrame:NSMakeRect(0, 0, 100, 100)] autorelease];
    names->grid = times->grid = grid;
    [scroll setDocumentView:grid];
    
    sheetScroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(kTimesW, 0, size.width - kTimesW, size.height - kHeadH)] autorelease];
    [sheetScroll setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [sheetScroll setHasVerticalScroller:YES];
    [sheetScroll setHasHorizontalScroller:YES];
    [sheetScroll setAutohidesScrollers:YES];
    [sheetScroll setBorderType:NSNoBorder];
    [sheetScroll setDrawsBackground:YES];
    [sheetScroll setBackgroundColor:rgb(0xf8f4ea, 1)];
    paper = [[[scorePaper alloc] initWithFrame:NSMakeRect(0, 0, 100, 100)] autorelease];
    [sheetScroll setDocumentView:paper];
    side = [[[scoreSide alloc] initWithFrame:NSMakeRect(0, 0, kTimesW, size.height - kHeadH)] autorelease];
    [side setAutoresizingMask:NSViewHeightSizable];
    side->paper = paper;
    split = [[[trackerSplit alloc] initWithFrame:NSMakeRect(0, 0, kSplitW, size.height - kHeadH)] autorelease];
    [split setAutoresizingMask:NSViewHeightSizable];
    
#ifdef __APPLE__
    // Depuis macOS 14, une vue peut dessiner hors de son cadre : la première ligne, à moitié cachée, déborderait
    for (NSView *one in [NSArray arrayWithObjects:head, names, times, grid, paper, side, split, nil]) [one setClipsToBounds:YES];
#endif
    [back addSubview:head];
    [back addSubview:names];
    [back addSubview:times];
    [back addSubview:scroll];
    [back addSubview:sheetScroll];
    [back addSubview:side];
    [back addSubview:split];
    
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    grid->details = [defaults boolForKey:@"trackerDetails"];
    gridZoom = [defaults doubleForKey:@"trackerZoom"], sheetZoom = [defaults doubleForKey:@"scoreZoom"];
    if (!(gridZoom >= 0.5 && gridZoom <= 3)) gridZoom = 1;
    if (!(sheetZoom >= 0.5 && sheetZoom <= 3)) sheetZoom = 1;
    head->lit[ButtonDetails] = grid->details;
    [self setAsScore:NO];
    [window setInitialFirstResponder:grid];
    
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [[scroll contentView] setPostsBoundsChangedNotifications:YES];
    [center addObserver:self selector:@selector(scrolled:) name:NSViewBoundsDidChangeNotification object:[scroll contentView]];
    [scroll setPostsFrameChangedNotifications:YES];
    [center addObserver:self selector:@selector(fit) name:NSViewFrameDidChangeNotification object:scroll];
    [[sheetScroll contentView] setPostsBoundsChangedNotifications:YES];
    [center addObserver:self selector:@selector(scrolled:) name:NSViewBoundsDidChangeNotification object:[sheetScroll contentView]];
    [sheetScroll setPostsFrameChangedNotifications:YES];
    [center addObserver:self selector:@selector(fit) name:NSViewFrameDidChangeNotification object:sheetScroll];
    
#ifdef __APPLE__
    for (NSScrollView *one in [NSArray arrayWithObjects:scroll, sheetScroll, nil])
    {
        [center addObserver:self selector:@selector(liveScrolled:) name:NSScrollViewWillStartLiveScrollNotification object:one];
        [center addObserver:self selector:@selector(liveScrolled:) name:NSScrollViewDidLiveScrollNotification object:one];
    }
#endif
    
    [window center];
    [window setFrameAutosaveName:@"trackerWindow"];
    return self;
}

// L'utilisateur fait défiler : on le laisse regarder, et la musique reprend la main trois secondes plus tard.
// Une vue bouge aussi quand la fenêtre change de taille ou de contenu : ça, ça ne compte pas
- (void)touchedByHand:(NSScrollView *)view
{
    if (view == sheetScroll) slidAt = [NSDate timeIntervalSinceReferenceDate];
    else touched = [NSDate timeIntervalSinceReferenceDate];
}

- (void)liveScrolled:(NSNotification *)notification { [self touchedByHand:[notification object]]; }

- (void)scrolled:(NSNotification *)notification
{
    const BOOL page = [notification object] == [sheetScroll contentView];
#ifndef __APPLE__
    if (!moving) [self touchedByHand:page ? sheetScroll : scroll];
#endif
    if (page) { [side setNeedsDisplay:YES]; return; }
    [names setNeedsDisplay:YES];
    [times setNeedsDisplay:YES];
    if (!moving) [[self window] invalidateCursorRectsForView:names];
}

// La grille remplit au moins la fenêtre
- (void)fit
{
    const NSSize seen = [[scroll contentView] bounds].size;
    const NSSize size = grid->rows ? NSMakeSize(MAX(grid->total, seen.width), MAX(grid->rows * kRowH + 34, seen.height)) : seen;
    if (!NSEqualSizes(size, [grid frame].size)) [grid setFrameSize:size];
    
    const NSSize page = [[sheetScroll contentView] bounds].size, wanted = [paper wanted];
    const NSSize sheetSize = NSMakeSize(MAX(page.width, wanted.width), MAX(page.height, wanted.height));
    if (!NSEqualSizes(sheetSize, [paper frame].size)) [paper setFrameSize:sheetSize];
}

- (void)columnsChanged
{
    [self fit];
    [names setNeedsDisplay:YES];
    [[self window] invalidateCursorRectsForView:names];
}

// Le bord gauche ne bouge pas, sauf s'il le faut pour rester sur l'écran
- (void)setContentWidth:(CGFloat)width
{
    NSWindow *window = [self window];
#ifdef __APPLE__
    if ([window styleMask] & NSWindowStyleMaskFullScreen) return;
#endif
    NSRect frame = [window frame];
    const NSRect screen = [([window screen] ? [window screen] : [NSScreen mainScreen]) visibleFrame];
    width = MAX(width, [window minSize].width) + NSWidth(frame) - NSWidth([[window contentView] frame]);
    if (NSWidth(screen) > 0) width = MIN(width, NSWidth(screen));
    if (fabs(width - NSWidth(frame)) < 1) return;
    if (NSWidth(screen) > 0 && NSMinX(frame) + width > NSMaxX(screen)) frame.origin.x = MAX(NSMinX(screen), NSMaxX(screen) - width);
    frame.size.width = width;
    [window setFrame:frame display:YES];
}

// Le tracker seul prend juste la place de ses colonnes. Avec la partition, la fenêtre retrouve la largeur qu'on lui avait donnée
- (CGFloat)gridWidth
{
    CGFloat bar = 0;
#ifdef __APPLE__
    if ([NSScroller preferredScrollerStyle] == NSScrollerStyleLegacy) bar = [NSScroller scrollerWidthForControlSize:NSControlSizeRegular scrollerStyle:NSScrollerStyleLegacy];
#else
    bar = [NSScroller scrollerWidth] + 2;
#endif
    return ceil((kTimesW + MAX(grid->total, 160)) * gridZoom) + bar;
}

- (NSString *)widthKey { return withGrid ? @"bothWidth" : @"scoreWidth"; }

- (void)fitWindow
{
    [[self window] setMinSize:NSMakeSize(withSheet ? [head wanted] : 280, 260)]; // les réglages de la partition prennent de la place
    if (withSheet)
    {
        const CGFloat kept = [[NSUserDefaults standardUserDefaults] doubleForKey:[self widthKey]];
        [self setContentWidth:kept > 0 ? kept : withGrid ? 1240 : 980];
    }
    else if (grid->rows) [self setContentWidth:MAX([self gridWidth], [head wanted])];
}

- (void)windowDidResize:(NSNotification *)notification
{
    [self arrange];
    if (!withSheet || settling) return;
#ifdef __APPLE__
    if ([[self window] styleMask] & NSWindowStyleMaskFullScreen) return;
#endif
    [[NSUserDefaults standardUserDefaults] setDouble:NSWidth([[[self window] contentView] frame]) forKey:[self widthKey]];
}

#pragma mark Le zoom

// Les bords fixes dessinent à la même échelle que ce qui défile à côté
static void place(NSView *view, NSRect frame, CGFloat zoom)
{
    [view setFrame:frame];
    [view setBoundsSize:NSMakeSize(NSWidth(frame) / zoom, NSHeight(frame) / zoom)];
    [view setNeedsDisplay:YES];
}

static void magnify(NSScrollView *view, CGFloat zoom)
{
#ifdef __APPLE__
    if (fabs([view magnification] - zoom) < 0.001) return;
    const NSRect seen = [[view contentView] bounds];
    [view setMagnification:zoom centeredAtPoint:NSMakePoint(NSMinX(seen), NSMidY(seen))];
#else
    NSClipView *clip = [view contentView];
    const NSRect seen = [clip bounds], frame = [clip frame];
    [clip setBoundsSize:NSMakeSize(NSWidth(frame) / zoom, NSHeight(frame) / zoom)];
    [clip setBoundsOrigin:seen.origin];
#endif
}

- (void)zoomGrid:(CGFloat)a sheet:(CGFloat)b
{
    gridZoom = MAX(0.5, MIN(3, a));
    sheetZoom = MAX(0.5, MIN(3, b));
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setDouble:gridZoom forKey:@"trackerZoom"];
    [defaults setDouble:sheetZoom forKey:@"scoreZoom"];
    const BOOL before = moving;
    moving = YES;
    if (!withSheet) [self fitWindow]; // le tracker seul garde la largeur de ses colonnes
    [self arrange];
    moving = before;
    touched = slidAt = 0;
    grid->playing = -1;
    [self redraw];
    [[self window] invalidateCursorRectsForView:names];
}

// Le cran suivant, dans un sens ou dans l'autre
static CGFloat nextZoom(CGFloat zoom, BOOL more)
{
    static const CGFloat steps[] = { 0.5, 0.6, 0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3 };
    if (more) { for (int i = 0; i < 12; i++) if (steps[i] > zoom + 0.01) return steps[i]; return 3; }
    for (int i = 11; i >= 0; i--) if (steps[i] < zoom - 0.01) return steps[i];
    return 0.5;
}

// Le menu et le clavier agissent sur ce qu'on voit
- (void)zoomIn { [self zoomGrid:withGrid ? nextZoom(gridZoom, YES) : gridZoom sheet:withSheet ? nextZoom(sheetZoom, YES) : sheetZoom]; }
- (void)zoomOut { [self zoomGrid:withGrid ? nextZoom(gridZoom, NO) : gridZoom sheet:withSheet ? nextZoom(sheetZoom, NO) : sheetZoom]; }
- (void)zoomNone { [self zoomGrid:withGrid ? 1 : gridZoom sheet:withSheet ? 1 : sheetZoom]; }
- (void)pickZoom:(id)sender { const CGFloat zoom = [sender tag] / 100.0; [self zoomGrid:withGrid ? zoom : gridZoom sheet:withSheet ? zoom : sheetZoom]; }

// Deux doigts sur le trackpad : seulement la vue qui est dessous
- (void)pinch:(NSView *)view by:(CGFloat)factor
{
    [self zoomGrid:view == grid ? gridZoom * factor : gridZoom sheet:view == paper ? sheetZoom * factor : sheetZoom];
}

- (NSMenu *)zoomMenu
{
    static const int levels[] = { 50, 75, 100, 125, 150, 200 };
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    NSString *titles[] = { L(@"Zoom In"), L(@"Zoom Out"), L(@"Actual Size") }, *keys[] = { @"+", @"-", @"0" };
    SEL actions[] = { @selector(zoomIn), @selector(zoomOut), @selector(zoomNone) };
    for (int i = 0; i < 3; i++) [[self add:titles[i] to:menu action:actions[i] tag:0 on:NO] setKeyEquivalent:keys[i]];
    [menu addItem:[NSMenuItem separatorItem]];
    for (int i = 0; i < 6; i++)
        [self add:[NSString stringWithFormat:@"%d %%", levels[i]] to:menu action:@selector(pickZoom:) tag:levels[i]
               on:(!withGrid || lrint(gridZoom * 100) == levels[i]) && (!withSheet || lrint(sheetZoom * 100) == levels[i])];
    return menu;
}

// Où va chaque chose : le tracker à gauche, la partition à droite, ou l'un des deux partout
- (void)arrange
{
    const BOOL before = moving;
    moving = YES;
    const NSSize all = [[[self window] contentView] bounds].size;
    const CGFloat height = all.height - kHeadH, wide = [[NSUserDefaults standardUserDefaults] doubleForKey:@"trackerSplit"];
    // Sans choix de l'utilisateur, le tracker montre ses colonnes, tant que la partition garde la moitié
    CGFloat x = !withGrid ? 0 : !withSheet ? all.width : wide > 0 ? wide : MIN([self gridWidth], all.width / 2);
    if (withGrid && withSheet) x = round(MAX(kTimesW * gridZoom + 60, MIN(x, all.width - kSplitW - 320)));
    if (withGrid)
    {
        const CGFloat top = round(kNamesH * gridZoom), edge = round(kTimesW * gridZoom);
        place(names, NSMakeRect(0, height - top, x, top), gridZoom);
        place(times, NSMakeRect(0, 0, edge, height - top), gridZoom);
        [scroll setFrame:NSMakeRect(edge, 0, x - edge, height - top)];
        magnify(scroll, gridZoom);
    }
    if (withGrid && withSheet)
    {
        [split setFrame:NSMakeRect(x, 0, kSplitW, height)];
        x += kSplitW;
    }
    if (withSheet)
    {
        const CGFloat width = round([scoreSide widthFor:paper->sheet] * sheetZoom);
        place(side, NSMakeRect(x, 0, width, height), sheetZoom);
        [sheetScroll setFrame:NSMakeRect(x + width, 0, all.width - x - width, height)];
        magnify(sheetScroll, sheetZoom);
    }
    [self fit];
    moving = before;
    [[self window] invalidateCursorRectsForView:split];
}

- (void)splitAt:(CGFloat)x
{
    [[NSUserDefaults standardUserDefaults] setDouble:x forKey:@"trackerSplit"];
    [self arrange];
    [self redraw];
}

- (void)showGrid:(BOOL)tracker sheet:(BOOL)score
{
    const BOOL other = withGrid != tracker || withSheet != score;
    withGrid = head->withGrid = tracker;
    withSheet = head->withSheet = score;
    head->lit[ButtonTracker] = tracker && !score;
    head->lit[ButtonScore] = score && !tracker;
    head->lit[ButtonBoth] = tracker && score;
    [names setHidden:!tracker];
    [times setHidden:!tracker];
    [scroll setHidden:!tracker];
    [side setHidden:!score];
    [sheetScroll setHidden:!score];
    [split setHidden:!(tracker && score)];
    [head endTempo:NO];
    const BOOL before = moving;
    moving = YES;
    if (other)
    {
        settling = YES;
        [self fitWindow];
        settling = NO;
    }
    [self arrange];
    moving = before;
    touched = slidAt = 0; // la vue qui arrive rejoint la musique tout de suite
    grid->playing = -1;
    [self redraw];
    [[self window] makeFirstResponder:tracker ? (NSView *)grid : (NSView *)paper];
    [[self window] invalidateCursorRectsForView:names];
    [[self window] invalidateCursorRectsForView:head];
}

- (void)setAsScore:(BOOL)yes { [self showGrid:!yes sheet:yes]; }
- (void)showBoth { [self showGrid:YES sheet:YES]; }
- (void)showTracker { [self setAsScore:NO]; }
- (void)showScore { [self setAsScore:YES]; }

- (void)toggleDetails
{
    grid->details = head->lit[ButtonDetails] = !grid->details;
    [[NSUserDefaults standardUserDefaults] setBool:grid->details forKey:@"trackerDetails"];
    [grid measure];
    if (!withSheet) [self fitWindow];
    [self arrange];
    [self columnsChanged];
    [self redraw];
}

- (void)redraw
{
    [head setNeedsDisplay:YES];
    [names setNeedsDisplay:YES];
    [times setNeedsDisplay:YES];
    [grid setNeedsDisplay:YES];
    [paper setNeedsDisplay:YES];
    [side setNeedsDisplay:YES];
}

#pragma mark Lire une partition

- (void)forgetJob
{
    if (job) ((trackerJob *)job)->stop = 1;
    [job release];
    job = nil;
}

static void change(NSString **text, NSString *fresh)
{
    [fresh retain];
    [*text release];
    *text = fresh;
}

- (void)read:(NSDictionary *)track of:(NSArray *)list
{
    if (isSame(track, shown) && (job || grid->rows)) return; // il est déjà là
    [self forgetJob];
    [track retain];
    [shown release];
    shown = track;
    [list retain];
    [shownList release];
    shownList = list;
    row = -1;
    touched = slidAt = 0;
    
    NSString *file = [track objectForKey:@"fileLocation"];
    change(&head->title, shownTitle([track objectForKey:@"trackTitle"]));
    change(&head->file, [NSString stringWithFormat:L(@"%@  -  track %@"), [file lastPathComponent], [track objectForKey:@"trackNumber"]]);
    [head endTempo:NO];
    choice = choiceOf(track);
    change(&head->facts, nil);
    change(&head->meter, nil);
    change(&head->tempo, L(@"Reading the score…"));
    [paper showSheet:NULL];
    [grid show:nil];
    [grid say:L(@"Reading the score…")];
    [self fit];
    [self redraw];
    
    trackerJob *mine = [[trackerJob jobFor:track of:list] retain];
    job = [mine retain];
    dispatch_async(workQueue(), ^{
        [mine read];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (mine == job) [self found:mine];
            [mine release];
        });
    });
    [self startTimer];
}

- (void)found:(trackerJob *)mine
{
    const TRACK_SONG *song = mine->song;
    [paper showSheet:mine->sheet]; // la grille garde la recherche, et la partition avec elle
    [grid show:mine];
    [self forgetJob];
    if (grid->rows)
        change(&head->facts, [NSString stringWithFormat:L(@"Loaded at %04X-%04X   INIT %04X   PLAY %04X   Score read by %04X"),
                              mine->load, mine->end & 0xFFFF, mine->init, mine->play, song->reader]);
    [grid say:L(@"KSS-X could not find the score of this song.")];
    [self describe];
    if (withSheet) [[self window] setMinSize:NSMakeSize([head wanted], 260)];
    else [self fitWindow];
    [self arrange];
    moving = YES;
    [grid scrollPoint:NSZeroPoint];
    [paper scrollPoint:NSZeroPoint];
    [[self window] invalidateCursorRectsForView:names];
    moving = NO;
    touched = slidAt = 0;
    [self redraw];
}

#pragma mark Corriger la partition

static NSString *finestName(int finest)
{
    static const struct { int size; const char *name; } sizes[] = { { 48, "1/4" }, { 24, "1/8" }, { 16, "1/8 T" }, { 12, "1/16" }, { 8, "1/16 T" }, { 6, "1/32" }, { 4, "1/32 T" }, { 3, "1/64" } };
    for (int i = 0; i < 8; i++) if (sizes[i].size == finest) return [NSString stringWithUTF8String:sizes[i].name];
    return @"1/64";
}

- (void)describe
{
    const SHEET *sheet = paper->sheet;
    [head endTempo:NO];
    if (sheet == NULL)
    {
        change(&head->tempo, L(@"KSS-X could not find the score of this song."));
        change(&head->meter, nil);
    }
    else
    {
        NSString *value = [NSString stringWithFormat:@"%.1f", sheet->tempo];
        if ([value hasSuffix:@".0"]) value = [value substringToIndex:[value length] - 2];
        change(&head->tempo, [NSString stringWithFormat:@"\u2669%@ %@ %@", sheet->beat == QUARTER ? @"" : @".", sheet->varies ? @"\u2248" : @"=", value]);
        change(&head->meter, [NSString stringWithFormat:@"%d/%d", sheet->top, sheet->bottom]);
        change(&head->finest, finestName(sheet->finest));
    }
    head->lit[ButtonAuto] = isGuess(&choice);
    [head setNeedsDisplay:YES];
    [[self window] invalidateCursorRectsForView:head];
}

// Réécrit la partition avec ces corrections, sans relire le morceau. La page reste au même endroit de la musique
- (void)rewrite
{
    trackerJob *mine = grid->data;
    if (mine == nil || mine->song == NULL || paper->sheet == NULL) return;
    SHEET *fresh = SHEET_new(mine->song, mine->rate, &choice);
    if (fresh == NULL) { NSBeep(); choice = kGuess; return; }
    NSClipView *clip = [sheetScroll contentView];
    const double seen = SHEET_frame(paper->sheet, [paper atX:NSMinX([clip bounds])]);
    const CGFloat y = NSMinY([clip bounds]);
    SHEET *old = mine->sheet;
    [paper showSheet:fresh];
    mine->sheet = fresh;
    SHEET_delete(old);
    keepChoice(shown, &choice);
    [self fit];
    moving = YES;
    const CGFloat most = MAX(0, NSWidth([paper frame]) - NSWidth([clip bounds]));
    [clip scrollToPoint:NSMakePoint(MIN(most, MAX(0, [paper xOf:SHEET_at(fresh, seen)] - 12)), y)];
    [sheetScroll reflectScrolledClipView:clip];
    moving = NO;
    [self describe];
    [self redraw];
}

// Toucher au tempo ou à la signature fixe les deux, tels qu'on les voit
- (void)holdMeter
{
    const SHEET *sheet = paper->sheet;
    if (choice.tempo > 0) return;
    choice.tempo = sheet->tempo * sheet->beat / QUARTER;
    choice.top = sheet->top;
    choice.bottom = sheet->bottom;
}

// Le pas du morceau est connu : un temps en vaut 2, 3, 4, 6, 8... On passe au tempo voisin qui tombe juste
- (void)nextTempo:(int)way
{
    static const int sizes[] = { 1, 2, 3, 4, 6, 8, 12, 16, 24 };
    const SHEET *sheet = paper->sheet;
    if (sheet == NULL) return;
    [self holdMeter];
    const double now = 60.0 * grid->data->rate / choice.tempo; // la noire, en images
    double best = 0;
    for (int i = 0; i < 9; i++)
    {
        const double length = sheet->step * sizes[i], tempo = 60.0 * grid->data->rate / length;
        if (tempo < 30 || tempo > 400 || fabs(length / now - 1) < 0.02 || (length < now) != (way > 0)) continue;
        if (best == 0 || fabs(log(tempo / choice.tempo)) < fabs(log(best / choice.tempo))) best = tempo;
    }
    if (best == 0) { NSBeep(); return; }
    choice.tempo = best;
    [self rewrite];
}

- (void)slower { [self nextTempo:-1]; }
- (void)faster { [self nextTempo:1]; }

- (void)writeTempo:(double)tempo
{
    const SHEET *sheet = paper->sheet;
    if (sheet == NULL || fabs(tempo - sheet->tempo) < 0.06) return;
    if (tempo < 20 || tempo > 400) { NSBeep(); return; }
    [self holdMeter];
    choice.tempo = tempo * sheet->beat / QUARTER;
    [self rewrite];
}

- (void)addTempo:(int)more
{
    const SHEET *sheet = paper->sheet;
    if (sheet == NULL) return;
    double tempo = more > 0 ? floor(sheet->tempo + 0.01) + more : ceil(sheet->tempo - 0.01) + more;
    if (fabs(tempo - sheet->tempo) <= 0.51) tempo += more > 0 ? 1 : -1; // 112 veut dire 112,5 : on n'avancerait pas
    [self writeTempo:tempo];
}

- (void)guessAgain
{
    if (isGuess(&choice)) return;
    choice = kGuess;
    [self rewrite];
}

- (void)startMeasure:(id)sender
{
    choice.first = paper->picked;
    [self rewrite];
}

- (NSMenuItem *)add:(NSString *)title to:(NSMenu *)menu action:(SEL)action tag:(int)tag on:(BOOL)on
{
    NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""] autorelease];
    [item setTarget:self];
    [item setTag:tag];
    if (on) [item setState:NSControlStateValueOn];
    [menu addItem:item];
    return item;
}

- (NSMenu *)meterMenu
{
    static const int meters[] = { 204, 304, 404, 504, 604, 704, 0, 308, 508, 608, 708, 908, 1208 };
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    for (int i = 0; paper->sheet && i < 13; i++)
    {
        if (meters[i] == 0) { [menu addItem:[NSMenuItem separatorItem]]; continue; }
        const int top = meters[i] / 100, bottom = meters[i] % 100;
        [self add:[NSString stringWithFormat:@"%d/%d", top, bottom] to:menu action:@selector(pickMeter:) tag:meters[i] on:top == paper->sheet->top && bottom == paper->sheet->bottom];
    }
    return menu;
}

- (void)pickMeter:(id)sender
{
    [self holdMeter];
    choice.top = (int)[sender tag] / 100;
    choice.bottom = (int)[sender tag] % 100;
    [self rewrite];
}

- (NSMenu *)finestMenu
{
    static const int sizes[] = { 24, 12, 6, 0, 16, 8 };
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    [self add:L(@"Automatic") to:menu action:@selector(pickFinest:) tag:0 on:choice.finest == 0];
    [menu addItem:[NSMenuItem separatorItem]];
    for (int i = 0; i < 6; i++)
    {
        if (sizes[i] == 0) { [menu addItem:[NSMenuItem separatorItem]]; continue; }
        [self add:finestName(sizes[i]) to:menu action:@selector(pickFinest:) tag:sizes[i] on:choice.finest == sizes[i]];
    }
    return menu;
}

- (void)pickFinest:(id)sender
{
    choice.finest = (int)[sender tag];
    [self rewrite];
}

#pragma mark Imprimer

- (void)printScore
{
    if (shown == nil || paper->sheet == NULL) { NSBeep(); return; }
    [head endTempo:YES];
    [scorePrint printSheet:paper->sheet title:shownTitle([shown objectForKey:@"trackTitle"]) key:choiceKey(shown)];
}

#pragma mark Fichiers MIDI

static void alertMidi(NSString *title, NSString *message)
{
    [darkAlert runWithTitle:title message:message notes:nil buttons:[NSArray arrayWithObject:L(@"OK")]];
}

- (void)saveMidi
{
    if (shown) [trackerWindow exportMidi:[NSArray arrayWithObject:shown] of:shownList];
}

+ (void)exportMidi:(NSArray *)tracks of:(NSArray *)list
{
    NSMutableArray *jobs = [NSMutableArray array], *paths = [NSMutableArray array];
    for (NSDictionary *track in tracks)
    {
        if (![self canShow:track]) continue;
        const NSUInteger place = list ? [list indexOfObjectIdenticalTo:track] : NSNotFound;
        [jobs addObject:[trackerJob jobFor:track of:list]];
        [paths addObject:[m3uParser nameOfTrack:track number:(place == NSNotFound ? 1 : place + 1) of:MAX(1, [list count])]];
    }
    if ([jobs count] == 0) return;
    
    // Un morceau : on choisit son nom. Plusieurs : on choisit le dossier
    NSString *folder = nil;
    if ([jobs count] == 1)
    {
        NSSavePanel *panel = [NSSavePanel savePanel];
        [panel setTitle:L(@"Export as MIDI")];
        [panel setAllowedFileTypes:[NSArray arrayWithObject:@"mid"]];
        [panel setNameFieldStringValue:[paths objectAtIndex:0]];
        if (runPanel(panel, @"folderMidi") != NSModalResponseOK) return;
        [paths replaceObjectAtIndex:0 withObject:[[panel URL] path]];
    }
    else
    {
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        [panel setTitle:L(@"Export as MIDI")];
        [panel setCanChooseFiles:NO];
        [panel setCanChooseDirectories:YES];
        [panel setCanCreateDirectories:YES];
        [panel setPrompt:L(@"Export")];
        if (runPanel(panel, @"folderMidi") != NSModalResponseOK) return;
        folder = [[panel URL] path];
        for (NSUInteger i = 0; i < [paths count]; i++)
        {
            // Un fichier déjà là n'est jamais écrasé : 01-Titre 2.mid
            NSString *name = [paths objectAtIndex:i], *path = nil;
            for (int n = 1; path == nil; n++)
            {
                NSString *more = n == 1 ? @"" : [NSString stringWithFormat:@" %d", n];
                path = [folder stringByAppendingPathComponent:[NSString stringWithFormat:@"%@%@.mid", name, more]];
                if ([[NSFileManager defaultManager] fileExistsAtPath:path] || [[paths subarrayWithRange:NSMakeRange(0, i)] containsObject:path]) path = nil;
            }
            [paths replaceObjectAtIndex:i withObject:path];
        }
    }
    
    dispatch_async(workQueue(), ^{
        NSMutableArray *empty = [NSMutableArray array];
        BOOL refused = NO;
        for (NSUInteger i = 0; i < [jobs count] && !refused; i++)
        {
            trackerJob *one = [jobs objectAtIndex:i];
            @autoreleasepool
            {
                [one read];
                NSData *data = [one midi];
                if (data == nil) [empty addObject:[one->title length] ? one->title : [one->file lastPathComponent]];
                else refused = ![data writeToFile:[paths objectAtIndex:i] atomically:YES];
                TRACK_delete(one->song); // une longue liste ne garde pas tout en mémoire
                SHEET_delete(one->sheet);
                one->song = NULL;
                one->sheet = NULL;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (refused) alertMidi(L(@"The MIDI file was not saved"), L(@"KSS-X can't write in this folder."));
            else if ([empty count]) alertMidi(L(@"No score to export"), [empty componentsJoinedByString:@"\n"]);
            if (!refused && folder && [empty count] < [jobs count]) [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:folder isDirectory:YES]];
        });
    });
}

#pragma mark Suivre la musique

- (void)startTimer
{
    if (timer) return;
    timer = [NSTimer timerWithTimeInterval:1.0 / 60 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
}

- (void)windowWillClose:(NSNotification *)notification
{
    [timer invalidate];
    timer = nil;
    [self forgetJob];
    [shown release];
    shown = nil;
    [shownList release];
    shownList = nil;
    row = -1;
    [paper showSheet:NULL];
    [grid show:nil];
}

- (void)tick:(NSTimer *)sender
{
    if (grid->rows == 0) return;
    int now = -1;
    if ([trackerEngine songNumber] == [[shown objectForKey:@"trackNumber"] intValue] && [[trackerEngine kssFile] isEqual:[shown objectForKey:@"fileLocation"]])
        now = [trackerEngine heardFrame];
    row = now < 0 ? -1 : MAX(0, [grid rowAtFrame:TRACK_fold(grid->data->song, now)]);
    if (row >= 0) following = YES;
    if (withSheet) [self followSheet:now];
    if (!withGrid || row == grid->playing) return;
    
    grid->playing = row;
    [grid setNeedsDisplayInRect:[grid visibleRect]]; // les notes tenues changent aussi de couleur, plus haut
    [times setNeedsDisplay:YES];
    
    // La ligne reste au milieu, sauf si on vient de faire défiler à la main
    if (row < 0 || [NSDate timeIntervalSinceReferenceDate] - touched < 3) return;
    NSClipView *clip = [scroll contentView];
    const NSRect seen = [clip bounds];
    const CGFloat most = MAX(0, NSHeight([grid frame]) - NSHeight(seen));
    const CGFloat y = MIN(most, MAX(0, round(row * kRowH + kRowH / 2 - NSHeight(seen) / 2)));
    if (y == NSMinY(seen)) return;
    moving = YES;
    [clip scrollToPoint:NSMakePoint(NSMinX(seen), y)];
    [scroll reflectScrolledClipView:clip];
    moving = NO;
}

// La partition glisse sous le curseur, qui reste au premier tiers
- (void)followSheet:(int)now
{
    const SHEET *sheet = paper->sheet;
    if (sheet == NULL) return;
    const int frame = now < 0 ? -1 : TRACK_fold(grid->data->song, now);
    const NSTimeInterval clock = [NSDate timeIntervalSinceReferenceDate];
    const BOOL moved = frame != paper->frame;
    if (moved) advanced = clock;
    paper->frame = frame;
    paper->now = frame < 0 ? -1 : MAX(0, MIN(sheet->end - 0.01, SHEET_at(sheet, frame)));
    
    NSClipView *clip = [sheetScroll contentView];
    const NSRect seen = [clip bounds];
    BOOL slid = NO;
    if (frame >= 0 && clock - slidAt >= 3 && clock - advanced < 1) // en pause, la page reste où on l'a mise
    {
        const CGFloat most = MAX(0, NSWidth([paper frame]) - NSWidth(seen));
        const CGFloat aim = MIN(most, MAX(0, [paper xOf:paper->now] - NSWidth(seen) * 0.33)), gap = aim - NSMinX(seen);
        // Un petit écart se rattrape en douceur, un saut se fait d'un coup
        const CGFloat x = fabs(gap) > NSWidth(seen) * 0.5 ? aim : NSMinX(seen) + gap * 0.25;
        if (fabs(x - NSMinX(seen)) > 0.05)
        {
            moving = YES;
            [clip scrollToPoint:NSMakePoint(x, NSMinY(seen))];
            [sheetScroll reflectScrolledClipView:clip];
            moving = NO;
            slid = YES;
        }
    }
    if (moved || slid) [paper setNeedsDisplayInRect:[paper visibleRect]];
}

@end
