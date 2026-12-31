/* midiFile.h : ce que le tracker a lu, en fichier MIDI standard (.mid, type 1) : une piste par voix.
 * Le tempo, les mesures et l'armure sont ceux de la partition (scoreSheet.h) ; les notes gardent leur instant exact. */
#ifndef _MIDIFILE_H_
#define _MIDIFILE_H_

#include "tracker.h"
#include "scoreSheet.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Les octets du fichier, à libérer avec free. NULL : rien à écrire. title : en UTF-8.
 * most : où s'arrêter, en images, quand la boucle n'a pas été trouvée. Sinon, le morceau y est une fois, boucle comprise. */
uint8_t *MIDI_write(const TRACK_SONG *song, const SHEET *sheet, int rate, int most, const char *title, uint32_t *size);

#ifdef __cplusplus
}
#endif

#endif
