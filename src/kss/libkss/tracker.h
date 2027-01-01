/* tracker.h : retrouve la partition codée dans un KSS.
 *
 * Personne ne connaît d'avance le format des partitions : chaque jeu a le sien. Mais le programme du jeu, lui, sait la
 * lire. On le fait donc tourner en silence, à toute vitesse, sur un Z80 où chaque octet garde une étiquette : l'endroit
 * du fichier d'où il vient. Quand une hauteur arrive à une puce, l'étiquette dit quel octet de la partition l'a demandée.
 *
 * Rien à voir avec la lecture : tout se passe à part, on peut l'appeler de n'importe quel fil. */
#ifndef _TRACKER_H_
#define _TRACKER_H_

#include "kss.h"

#ifdef __cplusplus
extern "C" {
#endif

enum { TRACK_PSG, TRACK_SCC, TRACK_OPLL, TRACK_DRUMS, TRACK_OPL, TRACK_MOON_FM, TRACK_MOON_WAVE };
enum { TRACK_BYTES = 12 };

typedef struct {
  int frame;              /* l'image où le programme lit la note, 0 : le premier appel de PLAY */
  int length;             /* jusqu'à la suivante, en images */
  int held;               /* ce qu'on en entend, en images : le reste est du silence */
  short voice;            /* place dans TRACK_SONG.voices */
  short note;             /* numéro MIDI, -1 : silence, -2 : bruit. Pour la rythmique FM : les bits de 0EH */
  uint8_t volume;         /* de 0 à 15 comme sur le PSG, quelle que soit la puce. 16 : l'enveloppe du PSG */
  uint8_t falls;          /* la hauteur s'effondre dès l'attaque : un tom ou une grosse caisse, pas une note */
  uint8_t tone;           /* OPLL : l'instrument, de 1 à 15 comme dans la puce. 0 : celui que le morceau a programmé */
  int bank;               /* -1 : hors des banques */
  uint16_t adr;           /* l'adresse de la note, vue du Z80 */
  uint16_t from;          /* celle du premier des octets lus avec elle */
  uint8_t count;          /* combien il y en a. 0 : la note s'entend, mais son octet n'a pas été retrouvé */
  uint8_t bytes[TRACK_BYTES];
} TRACK_NOTE;

typedef struct {
  int chip, number;       /* number commence à 1 */
  int first, count;       /* ses notes, qui se suivent dans TRACK_SONG.notes */
} TRACK_VOICE;

typedef struct {
  int voice_count;
  TRACK_VOICE voices[80];
  int note_count;
  TRACK_NOTE *notes;
  int frames;             /* images lues */
  int loop;               /* arrivé au bout, le morceau reprend à cette image. -1 : la boucle n'a pas été vue */
  int reader;             /* l'instruction qui lit les notes, -1 : pas trouvée */
} TRACK_SONG;

/* NULL : rien à lire (un VGM, un fichier abîmé, ou *stop devenu vrai).
 * others : d'autres morceaux du même fichier. Ils aident à reconnaître l'instruction qui lit les notes. */
TRACK_SONG *TRACK_read(const KSS *kss, int song, int frames, const int *others, int other_count, const volatile int *stop);
void TRACK_delete(TRACK_SONG *song);

/* L'image du morceau qui correspond à celle-ci, une fois la boucle repliée */
int TRACK_fold(const TRACK_SONG *song, int frame);

#ifdef __cplusplus
}
#endif

#endif
