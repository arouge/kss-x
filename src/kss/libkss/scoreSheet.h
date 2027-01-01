/* scoreSheet.h : transforme ce que le tracker a lu en vraie partition.
 *
 * Un KSS compte en images, 60 par seconde. Il ne dit rien du tempo, de la mesure ni de la tonalité : on les devine.
 * - le tempo : la plus grande durée dont toutes les autres sont des multiples ;
 * - la mesure : au bout de combien de temps la musique se ressemble. La longueur de la boucle, elle, est exacte ;
 * - la tonalité : les notes les plus jouées. */
#ifndef _SCORESHEET_H_
#define _SCORESHEET_H_

#include "tracker.h"

#ifdef __cplusplus
extern "C" {
#endif

enum { QUARTER = 48 }; /* toutes les positions : 48 par noire, une ronde en fait 192 */

enum { CLEF_G, CLEF_G_UP, CLEF_G_DOWN, CLEF_F, CLEF_F_UP, CLEF_F_DOWN, CLEF_DRUMS };
enum { SIGN_NONE = -9 };
enum { HEAD_NOTE, HEAD_X };

typedef struct {
  int at, length;     /* position et durée écrites */
  int from, until;    /* en images : quand elle s'entend, pour l'allumer */
  short measure;
  uint8_t value;      /* 0 ronde, 1 blanche, 2 noire, 3 croche, 4 double... */
  uint8_t dots;
  uint8_t triplet;    /* trois pour deux */
  uint8_t heads;      /* 0 : un silence */
  int8_t place[5];    /* 0 : la ligne du bas de la portée, 8 : celle du haut */
  int8_t sign[5];     /* l'altération à écrire, de -2 à 2. SIGN_NONE : aucune */
  uint8_t head[5];
  uint8_t up;         /* la queue monte */
  uint8_t tied;       /* liée à la suivante */
  int beam;           /* les notes de même numéro partagent leurs barres. 0 : aucune */
} SHEET_ITEM;

typedef struct {
  int chip, number;   /* comme dans TRACK_VOICE. TRACK_PSG et 0 : les percussions, prises dans toutes les voix */
  int clef;
  int low, high;      /* la note la plus basse et la plus haute, en places */
  int first, count;   /* dans SHEET.items */
} SHEET_VOICE;

typedef struct { int frame; double at; } SHEET_POINT;

typedef struct {
  double tempo;       /* noires par minute ; noires pointées si beat = 72 */
  int varies;         /* le tempo change en route : tempo est le plus courant */
  double step;        /* le pas trouvé, en images : toutes les durées en sont des multiples */
  int beat;           /* un temps : 48 ou 72 */
  int measure;        /* une mesure */
  int start;          /* où commence la première mesure entière, 0 : au début */
  int end;            /* la fin du morceau */
  int loop;           /* où il reprend, -1 : on ne sait pas */
  int top, bottom;    /* le chiffrage */
  int finest;         /* la plus petite durée écrite */
  int fifths;         /* l'armure : 1 un dièse, -1 un bémol... */
  int voice_count;
  SHEET_VOICE voices[81];
  int item_count;
  SHEET_ITEM *items;
  int point_count;
  SHEET_POINT *points; /* pour passer des images aux positions */
  double per_frame;    /* après le dernier point */
} SHEET;

/* Ce que l'utilisateur a corrigé. Zéro partout, et first à -1 : tout est deviné */
typedef struct {
  double tempo;       /* noires par minute, même en 6/8 */
  int top, bottom;    /* la signature */
  int finest;         /* la plus petite durée écrite, en positions : 12 pour une double croche */
  int first;          /* une image où commence une mesure */
} SHEET_CHOICE;

/* Du bruit, un son qui dégringole ou un claquement trop aigu pour être une note : une percussion. Laquelle, en numéro
 * General MIDI. 0 : c'est une vraie note, un silence, ou la rythmique FM */
enum { HIT_KICK = 36, HIT_SNARE = 38, HIT_HAT = 42, HIT_LOW_TOM = 45, HIT_MIDDLE_TOM = 47, HIT_HIGH_TOM = 50 };
int SHEET_hit(const TRACK_NOTE *note, int chip);

SHEET *SHEET_new(const TRACK_SONG *song, int rate, const SHEET_CHOICE *choice); /* NULL : rien à écrire. rate : images par seconde */
void SHEET_delete(SHEET *sheet);

double SHEET_at(const SHEET *sheet, double frame); /* l'endroit joué à cette image */
double SHEET_frame(const SHEET *sheet, double at);  /* et l'inverse */

/* Le début de la mesure numéro n (0 : la première, peut-être incomplète) */
int SHEET_measure(const SHEET *sheet, int n);
int SHEET_measure_count(const SHEET *sheet);

#ifdef __cplusplus
}
#endif

#endif
