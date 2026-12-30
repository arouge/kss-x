#ifndef _VGM_H_
#define _VGM_H_

#include <stdint.h>
#include "kss/kss.h"
#include "vm/vm.h"

#ifdef __cplusplus
extern "C" {
#endif

/**
 * KSS-X : les fichiers VGM (et VGZ, les mêmes compressés).
 *
 * Un VGM ne contient pas de programme : c'est la liste des écritures dans les puces, avec les attentes entre elles, comptées
 * à 44100 Hz. On la suit à la place du processeur ; les puces, la table de mixage et la baie n'y voient pas de différence.
 *
 * Seules les puces du MSX sont jouées : PSG, SCC et SCC+, OPLL, MSX-AUDIO (et ses cousines YM3526 et YM3812), MoonSound, et le
 * SN76489 des consoles Sega. Un morceau qui en fait sonner une autre est refusé : on n'en entendrait qu'un bout.
 */
typedef struct {
  int ok;             /* 0 : pas un VGM lisible, ou un morceau que KSS-X ne peut pas jouer */
  const char *chip;   /* la puce qui manque, NULL si ce n'est pas la raison */
  char title[512];    /* UTF-8, vide si le fichier ne le dit pas */
  double seconds;     /* du début à la fin, boucle comprise une fois */
  double loop;        /* durée de la boucle, 0 si le morceau s'arrête */
} VGM_INFO;

int VGM_is_vgm(const uint8_t *data, uint32_t size);              /* compressé ou non */
int VGM_read_info(const char *path, VGM_INFO *info);             /* un fichier, même dans un .zip. Renvoie info->ok */
KSS *VGM_to_kss(const uint8_t *data, uint32_t size);             /* NULL si on ne peut pas le jouer */

/* Où en est la lecture */
typedef struct {
  const KSS *song;
  uint32_t pos;
  int64_t wait;       /* échantillons à 44100 Hz avant la prochaine écriture */
  uint64_t part;
  int ended, loops;
  int lent;           /* la ROM d'ondes vient du morceau, pas de l'utilisateur */
} VGM_STATE;

/* À appeler après la remise à zéro des puces. Pour un KSS, remet les horloges du MSX. */
void VGM_reset(VGM_STATE *s, const KSS *song, VM *vm);
/* Avant chaque échantillon qui sort. rate : sa cadence, vsync : la vitesse voulue, 50 ou 60 */
void VGM_step(VGM_STATE *s, VM *vm, uint32_t rate, uint32_t vsync);

#ifdef __cplusplus
}
#endif

#endif
