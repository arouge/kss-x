#ifndef _KSSRATE_H_
#define _KSSRATE_H_

#include <stdint.h>
#include "vm/emu2413/emu2413.h"
#include "vm/emu8950/emu8950.h"

#ifdef __cplusplus
extern "C" {
#endif

/**
 * KSS-X : les voies FM à la cadence de la carte son.
 *
 * emu2413 et emu8950 calculent au rythme de la vraie puce, 49716 Hz, et ne convertissent que leur mélange. KSS-X a besoin de
 * chaque voie : on les convertit ici, toutes au même instant, avec le même filtre.
 *
 *   for (n = RATE_steps(r); n > 0; n--) { calculer un échantillon de la puce ; RATE_put(r, ses voies) ; }
 *   RATE_get(r, sortie);
 */
#define RATE_VOICES 16

typedef struct tagRATE RATE;

RATE *RATE_new(double from, double to, int voices);
void RATE_delete(RATE *r);
void RATE_reset(RATE *r);
void RATE_set_speed(RATE *r, double from, double to); /* une puce plus rapide ou plus lente que prévu */

/* Échantillons de la puce à calculer avant le prochain qui sort */
int RATE_steps(RATE *r);
void RATE_put(RATE *r, const int16_t *in);
void RATE_get(RATE *r, int16_t *out);

/* Tout d'un coup : un échantillon de chaque voie. Les puces doivent tourner à FM_NATIVE.
   out : 9 voies, puis BD, HH, SD, TOM, CYM ; et sur l'OPL, l'ADPCM */
#define FM_NATIVE(clk) (((clk) + 36) / 72)
void RATE_calc_opll(RATE *r, OPLL *opll, int16_t out[14]);
void RATE_calc_opl(RATE *r, OPL *opl, int16_t out[15]);

#ifdef __cplusplus
}
#endif

#endif
