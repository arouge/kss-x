// L'égaliseur paramétrique : le plugin Core Audio d'Apple (AUNBandEQ) et les points qu'on y place.
// La lecture, l'export et le glisser vers le Finder passent tous par ici : ils entendent la même chose.

#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AudioUnit/AudioUnit.h>

enum { kEqMaxPoints = 12 }; // au-delà d'une quinzaine, le plugin refuse

typedef enum { EqBell, EqLowShelf, EqHighShelf, EqLowCut, EqHighCut, EqNotch, EqTypeCount } EqType;

typedef struct {
    EqType type;
    float  freq;   // Hz, de 20 à 20000
    float  gain;   // dB, de -24 à +24 ; sans effet pour les coupures
    float  width;  // octaves, de 0.05 à 5 ; pour EqBell et EqNotch seulement
} EqPoint;

static inline BOOL eqHasGain(EqType type)  { return type <= EqHighShelf; }
static inline BOOL eqHasWidth(EqType type) { return type == EqBell || type == EqNotch; }

// Le plugin, et le nombre de points qu'il doit prévoir. eqPrepare s'appelle avant AudioUnitInitialize.
extern AudioComponentDescription eqDescription(void);
extern OSStatus eqPrepare(AudioUnit unit);
extern void eqApply(AudioUnit unit, const EqPoint *points, int count);

// Les points enregistrés. S'il n'y en a pas encore, ceux qui imitent les neuf curseurs des versions 1.2 et avant.
extern int  eqLoad(EqPoint points[kEqMaxPoints]);
extern void eqSave(const EqPoint *points, int count);

// Un réglage dans un fichier, pour le garder ou le donner. NO : fichier impossible à lire ou à écrire.
extern NSString * const eqFileExtension;
extern BOOL eqWriteFile(NSString *path, const EqPoint *points, int count);
extern BOOL eqReadFile(NSString *path, EqPoint points[kEqMaxPoints], int *count);

// Ce que les points font à une fréquence, en dB
extern float eqGainAt(const EqPoint *points, int count, float hz, float rate);
