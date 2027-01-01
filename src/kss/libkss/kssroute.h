#ifndef _KSSROUTE_H_
#define _KSSROUTE_H_

#include <stdint.h>
#include "vm/vm.h"

#ifdef __cplusplus
extern "C" {
#endif

/**
 * KSS-X : les notes d'une piste, jouées avec le son d'une autre.
 *
 * On lit les notes de la piste de départ dans les registres de sa puce, et une puce de rechange les joue avec le
 * timbre de la piste d'arrivée. Une piste reçoit donc toujours ce que le morceau avait écrit pour l'autre, jamais
 * ce que l'autre a reçu : un seul saut, même en boucle.
 *
 * Pistes : 0-2 PSG (ou SN76489), 3-7 SCC, 8-16 OPLL, 17-25 OPL, 26-43 MoonSound FM, 44-67 MoonSound Wave,
 * 68-83 appareils MIDI, en arrivée seulement. 84 la rythmique de l'OPLL, en départ seulement : ses cinq percussions ensemble.
 * 85 le bruit du PSG, en départ seulement : les coups des trois voies, chacun reconnu comme une percussion.
 * La puce ne dit pas quelle note joue un sample : ceux de la ROM ont leur accord dans kssyrw801.h, les autres sont mesurés.
 */
#define ROUTE_MIDIS 16
#define ROUTE_TRACKS (68 + ROUTE_MIDIS + 2)
#define ROUTE_DEVICES 9
#define ROUTE_DRUMS 5 /* HH, CYM, TOM, SD, BD */
enum { ROUTE_PSG = 0, ROUTE_SCC = 3, ROUTE_OPLL = 8, ROUTE_OPL = 17, ROUTE_MOON = 26, ROUTE_WAVE = 44, ROUTE_MIDI = 68, ROUTE_RHYTHM = ROUTE_MIDI + ROUTE_MIDIS, ROUTE_NOISE };

/* Un sample mono, de -1 à 1. Partagé sans copie : il doit vivre aussi longtemps que les moteurs qui s'en servent. */
typedef struct {
  const float *data;
  uint32_t length;
  float rate;    /* échantillons par seconde */
  float hz;      /* la note enregistrée */
  uint32_t loop; /* début de la boucle ; elle va jusqu'à la fin. length : aucune */
} ROUTE_SAMPLE;

/* Un opérateur FM, avec les valeurs de la puce */
typedef struct {
  uint8_t am, vib, sus, ksr; /* 0 ou 1 */
  uint8_t mult;              /* 0-15 */
  uint8_t ksl;               /* 0-3 : 0, 1,5, 3 ou 6 dB par octave */
  uint8_t tl;                /* 0-63, 0 : le plus fort */
  uint8_t ar, dr, sl, rr;    /* 0-15 */
  uint8_t wave;              /* 0-1 sur l'OPLL, 0-7 sur la MoonSound, sans effet sur l'OPL */
} ROUTE_OPERATOR;

/* Le son d'une piste d'arrivée. Tout à zéro : celui que le morceau lui donne */
typedef struct {
  uint8_t custom;     /* 1 : le son ci-dessous. 2 : l'instrument FM de la piste de départ, à mesure qu'il change ;
                         en MIDI, voir ROUTES.midi */
  int8_t octave;      /* -3 à 3, avec ou sans custom */
  int8_t cents;       /* -100 à 100, de même */
  int8_t wave[32];    /* SCC */
  ROUTE_OPERATOR op[2]; /* FM : modulateur, porteuse */
  uint8_t feedback;   /* 0-7 */
  uint8_t additive;   /* OPL et MoonSound : les deux opérateurs s'entendent */
  uint8_t program;    /* MoonSound Wave : instrument General MIDI de la ROM (1-128), ou 0 : le sample */
  const ROUTE_SAMPLE *sample;
  uint8_t bend;       /* MIDI : 1, la hauteur exacte, vibratos et glissés compris */
  uint8_t follow;     /* MIDI : 1, le volume du morceau en continu. 0 : seulement à l'attaque de la note */
} ROUTE_SOUND;

/* Un son d'un appareil MIDI */
typedef struct {
  uint8_t program; /* 1-128, 0 : aucun */
  int16_t bank;    /* MSB * 128 + LSB, -1 : aucune */
} ROUTE_MIDI_SOUND;

typedef struct {
  int8_t to[ROUTE_TRACKS]; /* la piste d'arrivée de chacune, ou -1 */
  ROUTE_SOUND sound[ROUTE_TRACKS];
  ROUTE_MIDI_SOUND midi[ROUTE_MIDIS][16]; /* custom 2 : le son qui remplace chaque instrument de l'OPLL (1-15) */
} ROUTES;

/* Ce qu'il faut envoyer à un appareil MIDI */
enum { ROUTE_NOTE_OFF, ROUTE_NOTE_ON, ROUTE_BEND, ROUTE_EXPRESSION, ROUTE_PROGRAM };
typedef struct {
  uint32_t at;    /* en échantillons, depuis la dernière collecte */
  uint8_t slot;   /* 0 à ROUTE_MIDIS - 1 */
  uint8_t kind;
  uint8_t note;
  uint16_t value; /* vélocité 1-127 ; hauteur 0-16383, 8192 au centre, +/- 2 demi-tons ; volume 0-127 ;
                     son : sa banque + 1, son numéro (1-128) est dans note */
} ROUTE_EVENT;

typedef struct tagROUTER ROUTER;

ROUTER *ROUTER_new(uint32_t rate);
void ROUTER_delete(ROUTER *r);
void ROUTER_reset(ROUTER *r);

/* Les instruments de la ROM d'ondes ont besoin d'elle : à appeler avant ROUTER_set, avec la vraie puce */
void ROUTER_use_rom(ROUTER *r, OPL4 *real);

/* L'instrument que joue une voie MoonSound Wave sans réglage, si la ROM est là */
int ROUTE_default_program(int channel);

/* Copié. Une arrivée n'accepte qu'un départ : le premier gagne. Peut être appelé pendant la lecture, mais toujours
   depuis le même fil. NULL : aucun câble. */
void ROUTER_set(ROUTER *r, const ROUTES *routes);

/* Un des 15 instruments de l'OPLL (1-15), avec les valeurs de ROUTE_SOUND */
void ROUTE_instrument(int number, ROUTE_SOUND *sound);

/* Ce que joue en ce moment une piste FM. Renvoie 1-15 si c'est un instrument de l'OPLL, 0 si c'est un son à elle, -1 si on
   ne sait pas. nearest : l'instrument de l'OPLL le plus proche (1-15). sound, nearest : NULL si inutiles */
int ROUTE_read_instrument(const VM *vm, int track, ROUTE_SOUND *sound, int *nearest);

/* L'instrument General MIDI (1-128) qui ressemble à un instrument de l'OPLL (1-15) */
int ROUTE_program_like(int instrument);

/* L'instrument General MIDI (1-128) auquel sert un sample de la ROM d'ondes (0-383), -1 pour une percussion, 0 si on ne sait pas */
int ROUTE_program_of_tone(int tone);

/* La note qu'un sample de la ROM joue à la vitesse 1 (octave 0, fnum 0), en numéro MIDI. 60 : elle n'est pas connue */
float ROUTE_note_of_tone(int tone);

/* L'onde que joue une voie du SCC quand le morceau ne lui en donne pas */
void ROUTE_default_wave(int channel, int8_t wave[32]);

/* Avant chaque échantillon : met en service les derniers branchements demandés. Renvoie 1 s'ils ont changé. */
int ROUTER_update(ROUTER *r);

/* Un échantillon, après le calcul des vraies puces. out : une valeur par piste, les 26 premières. sega : SN76489 */
void ROUTER_calc(ROUTER *r, VM *vm, int sega, const uint32_t mask[ROUTE_DEVICES], int16_t *out[26], int32_t moon[4]);

/* Les voies MoonSound du même échantillon, ajoutées à celles de la vraie puce. Renvoie 0 s'il n'y en a pas. */
int ROUTER_moon_voices(ROUTER *r, float out[84]);

/* Bit à 1 : la vraie voie n'est plus à entendre. device : 0 PSG, 1 SCC, 2 OPLL, 3 OPL, 4 MoonSound FM, 5 MoonSound Wave, 8 le bruit du PSG */
uint32_t ROUTER_busy(ROUTER *r, int device);
/* Bit à 1 : voie de départ, à calculer même si elle est muette (son enveloppe avance avec elle) */
uint32_t ROUTER_moved(ROUTER *r, int device);

/* Les événements MIDI des derniers échantillons. Renvoie leur nombre ; le compteur repart de zéro */
int ROUTER_take_events(ROUTER *r, ROUTE_EVENT *out, int max);

/* Après une pause, qui a fait taire les appareils : les notes tenues repartent */
void ROUTER_resume_midi(ROUTER *r);

/* La note que le morceau demande à une piste, en Hz, 0 si elle se tait. level : de 0 à 1 */
float ROUTE_note(VM *vm, int sega, int track, float *level);

/* Ce qu'on entend de chaque percussion de l'OPLL, de 0 à 1 */
void ROUTE_drum_levels(const VM *vm, float level[ROUTE_DRUMS]);

/* La même chose pour les percussions reconnues dans le bruit du PSG */
void ROUTER_noise_levels(const ROUTER *r, float level[ROUTE_DRUMS]);

/* La note d'un sample, en Hz, 0 s'il n'en a pas (un bruit, une percussion). loop : début de sa boucle, ou length */
float ROUTE_pitch(const float *data, int length, int loop, float rate);

#ifdef __cplusplus
}
#endif

#endif
