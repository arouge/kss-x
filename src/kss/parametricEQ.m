#import "parametricEQ.h"
#include <math.h>

static NSString * const kPointsKey = @"EQ_Points";

static float within(float value, float low, float high)
{
    return value > low ? (value < high ? value : high) : low; // une valeur illisible (NaN) donne low
}

static EqPoint cleaned(EqPoint p)
{
    if ((int)p.type < 0 || p.type >= EqTypeCount) p.type = EqBell;
    p.freq  = within(p.freq, 20, 20000);
    p.gain  = within(p.gain, -24, 24);
    p.width = within(p.width, 0.05f, 5);
    return p;
}

// ---------------------------------------------------------------------------
// Le plugin d'Apple
// ---------------------------------------------------------------------------
AudioComponentDescription eqDescription(void)
{
    AudioComponentDescription description = { kAudioUnitType_Effect, kAudioUnitSubType_NBandEQ, kAudioUnitManufacturer_Apple, 0, 0 };
    return description;
}

OSStatus eqPrepare(AudioUnit unit)
{
    UInt32 count = kEqMaxPoints;
    return AudioUnitSetProperty(unit, kAUNBandEQProperty_NumberOfBands, kAudioUnitScope_Global, 0, &count, sizeof(count));
}

static void setParameter(AudioUnit unit, AudioUnitParameterID parameter, int band, float value)
{
    AudioUnitSetParameter(unit, parameter + band, kAudioUnitScope_Global, 0, value, 0);
}

void eqApply(AudioUnit unit, const EqPoint *points, int count)
{
    static const UInt32 types[EqTypeCount] = {
        kAUNBandEQFilterType_Parametric, kAUNBandEQFilterType_LowShelf, kAUNBandEQFilterType_HighShelf,
        kAUNBandEQFilterType_2ndOrderButterworthHighPass, kAUNBandEQFilterType_2ndOrderButterworthLowPass,
        kAUNBandEQFilterType_BandStop
    };
    for (int band = 0; band < kEqMaxPoints; band++)
    {
        if (band < count)
        {
            EqPoint p = cleaned(points[band]);
            setParameter(unit, kAUNBandEQParam_FilterType, band, types[p.type]);
            setParameter(unit, kAUNBandEQParam_Frequency,  band, p.freq);
            setParameter(unit, kAUNBandEQParam_Bandwidth,  band, p.width);
            setParameter(unit, kAUNBandEQParam_Gain,       band, eqHasGain(p.type) ? p.gain : 0);
        }
        setParameter(unit, kAUNBandEQParam_BypassBand, band, band < count ? 0 : 1);
    }
}

// ---------------------------------------------------------------------------
// La courbe : les formules habituelles de Robert Bristow-Johnson
// ---------------------------------------------------------------------------
static float gainOfPoint(EqPoint p, float hz, float rate)
{
    double w = 2 * M_PI * fmin(p.freq, rate * 0.49) / rate, s = sin(w), c = cos(w);
    double A = pow(10, p.gain / 40), alpha, b0, b1, b2, a0, a1, a2;
    if (eqHasWidth(p.type)) alpha = s * sinh(log(2) / 2 * p.width * w / s);
    else alpha = s * M_SQRT1_2; // une pente de 12 dB par octave, sans bosse
    double root = 2 * sqrt(A) * alpha;
    
    switch (p.type)
    {
        case EqLowShelf:
            b0 = A * ((A + 1) - (A - 1) * c + root); b1 = 2 * A * ((A - 1) - (A + 1) * c); b2 = A * ((A + 1) - (A - 1) * c - root);
            a0 = (A + 1) + (A - 1) * c + root;       a1 = -2 * ((A - 1) + (A + 1) * c);    a2 = (A + 1) + (A - 1) * c - root;
            break;
        case EqHighShelf:
            b0 = A * ((A + 1) + (A - 1) * c + root); b1 = -2 * A * ((A - 1) + (A + 1) * c); b2 = A * ((A + 1) + (A - 1) * c - root);
            a0 = (A + 1) - (A - 1) * c + root;       a1 = 2 * ((A - 1) - (A + 1) * c);      a2 = (A + 1) - (A - 1) * c - root;
            break;
        case EqLowCut:
            b0 = (1 + c) / 2; b1 = -(1 + c); b2 = b0;
            a0 = 1 + alpha; a1 = -2 * c; a2 = 1 - alpha;
            break;
        case EqHighCut:
            b0 = (1 - c) / 2; b1 = 1 - c; b2 = b0;
            a0 = 1 + alpha; a1 = -2 * c; a2 = 1 - alpha;
            break;
        case EqNotch:
            b0 = 1; b1 = -2 * c; b2 = 1;
            a0 = 1 + alpha; a1 = -2 * c; a2 = 1 - alpha;
            break;
        default:
            b0 = 1 + alpha * A; b1 = -2 * c; b2 = 1 - alpha * A;
            a0 = 1 + alpha / A; a1 = -2 * c; a2 = 1 - alpha / A;
            break;
    }
    
    double x = sin(M_PI * fmin(hz, rate * 0.499) / rate);
    x *= x;
    double top    = (b0 + b1 + b2) * (b0 + b1 + b2) - 4 * (b0 * b1 + 4 * b0 * b2 + b1 * b2) * x + 16 * b0 * b2 * x * x;
    double bottom = (a0 + a1 + a2) * (a0 + a1 + a2) - 4 * (a0 * a1 + 4 * a0 * a2 + a1 * a2) * x + 16 * a0 * a2 * x * x;
    return (float)(10 * log10(fmax(top, 1e-12) / fmax(bottom, 1e-12)));
}

float eqGainAt(const EqPoint *points, int count, float hz, float rate)
{
    float total = 0;
    for (int i = 0; i < count; i++) total += gainOfPoint(points[i], hz, rate);
    return total;
}

// ---------------------------------------------------------------------------
// Les réglages enregistrés
// ---------------------------------------------------------------------------

// Jusqu'à la 1.2.1, neuf curseurs. On les remplace par neuf points, dont la courbe passe aux mêmes endroits.
static int pointsFromOldFaders(EqPoint *points)
{
    static const float centers[9] = { 28, 71, 158, 316, 707, 1590, 3536, 8874, 17889 };
    static const float widths[9]  = { 1.33f, 1.33f, 1, 1, 1.33f, 1, 1.33f, 1.33f, 0.66f };
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    float wanted[9];
    BOOL flat = YES;
    for (int i = 0; i < 9; i++)
    {
        wanted[i] = within([defaults floatForKey:[NSString stringWithFormat:@"EQ_Slider_%d", i]], -20, 20);
        if (fabsf(wanted[i]) >= 0.05f) flat = NO;
        points[i] = (EqPoint){ EqBell, centers[i], wanted[i], widths[i] };
    }
    if (flat) return 0;
    
    // Les points voisins s'additionnent : on corrige jusqu'à retrouver les bonnes hauteurs
    for (int pass = 0; pass < 30; pass++)
    {
        float error[9];
        for (int i = 0; i < 9; i++) error[i] = wanted[i] - eqGainAt(points, 9, centers[i], 44100);
        for (int i = 0; i < 9; i++) points[i].gain = within(points[i].gain + error[i] * 0.7f, -24, 24);
    }
    
    int count = 0;
    for (int i = 0; i < 9; i++)
        if (fabsf(points[i].gain) >= 0.1f) points[count++] = points[i];
    return count;
}

static NSArray *arrayOfPoints(const EqPoint *points, int count)
{
    NSMutableArray *all = [NSMutableArray array];
    for (int i = 0; i < count; i++)
        [all addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                        [NSNumber numberWithInt:points[i].type],    @"type",
                        [NSNumber numberWithFloat:points[i].freq],  @"freq",
                        [NSNumber numberWithFloat:points[i].gain],  @"gain",
                        [NSNumber numberWithFloat:points[i].width], @"width", nil]];
    return all;
}

static float number(NSDictionary *one, NSString *key)
{
    id value = [one objectForKey:key];
    return [value respondsToSelector:@selector(floatValue)] ? [value floatValue] : 0;
}

static int pointsOfArray(NSArray *all, EqPoint points[kEqMaxPoints])
{
    int count = 0;
    for (NSDictionary *one in all)
    {
        if (count == kEqMaxPoints) break;
        if (![one isKindOfClass:[NSDictionary class]]) continue;
        EqPoint p = { (EqType)number(one, @"type"), number(one, @"freq"), number(one, @"gain"), number(one, @"width") };
        points[count++] = cleaned(p);
    }
    return count;
}

int eqLoad(EqPoint points[kEqMaxPoints])
{
    NSArray *saved = [[NSUserDefaults standardUserDefaults] arrayForKey:kPointsKey];
    return saved ? pointsOfArray(saved, points) : pointsFromOldFaders(points);
}

void eqSave(const EqPoint *points, int count)
{
    [[NSUserDefaults standardUserDefaults] setObject:arrayOfPoints(points, count) forKey:kPointsKey];
}

// ---------------------------------------------------------------------------
// Les fichiers .kssxeq : une liste de propriétés, lisible dans un éditeur de texte
// ---------------------------------------------------------------------------
NSString * const eqFileExtension = @"kssxeq";
static NSString * const kFileKey = @"KSS-X Equalizer";

BOOL eqWriteFile(NSString *path, const EqPoint *points, int count)
{
    return [[NSDictionary dictionaryWithObject:arrayOfPoints(points, count) forKey:kFileKey] writeToFile:path atomically:YES];
}

BOOL eqReadFile(NSString *path, EqPoint points[kEqMaxPoints], int *count)
{
    NSArray *all = [[NSDictionary dictionaryWithContentsOfFile:path] objectForKey:kFileKey];
    if (![all isKindOfClass:[NSArray class]]) return NO; // un autre fichier
    *count = pointsOfArray(all, points);
    return YES;
}
