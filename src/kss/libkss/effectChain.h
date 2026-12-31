// La chaîne d'effets, entre la table de mixage et le volume général : égaliseur, réverbération, Audio Units et VST3, dans l'ordre du rack.
// La lecture, l'export et le glisser vers le Finder passent tous par CHAIN_process : ils entendent la même chose.
//
// CHAIN_process est fait pour le fil audio : ni attente, ni allocation. Le reste s'appelle depuis un seul fil à la fois.

#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AudioUnit/AudioUnit.h>
#include "vsthost.h"

enum { CHAIN_MOST = 12, CHAIN_FRAMES = 4096 };

typedef enum { ChainEQ, ChainReverb, ChainAU, ChainVST, ChainKindCount } ChainKind;

// Une Audio Unit, d'Apple ou d'un autre éditeur, avec ce qu'il lui faut pour travailler seule
typedef struct {
    AudioUnit    unit;
    const float *in[2];     // ce qu'elle va lire
    double       time;
    float        out[2][CHAIN_FRAMES];
} CHAIN_UNIT;

// which : l'effet voulu, pour ChainAU seulement. NULL en retour : elle ne veut pas démarrer, ou pas en stéréo.
extern CHAIN_UNIT *CHAIN_new_unit(ChainKind kind, const AudioComponentDescription *which, double rate, BOOL offline);
extern void CHAIN_delete_unit(CHAIN_UNIT *unit);

// Ses réglages, dans un bloc à garder. nil : elle n'en donne pas.
extern NSData *CHAIN_unit_state(CHAIN_UNIT *unit);
extern void CHAIN_set_unit_state(CHAIN_UNIT *unit, NSData *state);

typedef struct {
    ChainKind   kind;
    CHAIN_UNIT *unit;       // une Audio Unit ; non possédée
    VSTHOST    *vst;        // ou un VST3 ; non possédé
    volatile int on;
    float       mix;        // 0 : contourné, 1 : en marche. Entre les deux, un court fondu.
} CHAIN_SLOT;

typedef struct {
    CHAIN_SLOT slots[CHAIN_MOST];
    int        count;
    float      room[2][CHAIN_FRAMES];
} CHAIN;

// step : 1 pour deux tampons séparés, 2 s'ils sont entrelacés
extern void CHAIN_process(CHAIN *chain, float *left, float *right, int step, int frames);
extern void CHAIN_reset(CHAIN *chain); // entre deux morceaux exportés : oublie les échos du précédent
