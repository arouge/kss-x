#ifndef _KSSPLAY_H_
#define _KSSPLAY_H_

#include <stdint.h>

#include "filters/filter.h"
#include "filters/rc_filter.h"
#include "filters/dc_filter.h"
#include "kss/kss.h"
#include "vm/vm.h"
#include "kssroute.h"
#include "vgm.h"

#ifdef __cplusplus
extern "C" {
#endif

#define KSSPLAY_VOL_BITS 9
#define KSSPLAY_VOL_RANGE (48.0 * 2)
#define KSSPLAY_VOL_STEP (KSSPLAY_VOL_RANGE / (1 << KSSPLAY_VOL_BITS))
#define KSSPLAY_VOL_MAX ((1 << (KSSPLAY_VOL_BITS - 1)) - 1)
#define KSSPLAY_VOL_MIN (-(1 << (KSSPLAY_VOL_BITS - 1)))
#define KSSPLAY_MUTE (1 << KSSPLAY_VOL_BITS)
#define KSSPLAY_VOL_MASK ((1 << KSSPLAY_VOL_BITS) - 1)

typedef struct tagKSSPLAY KSSPLAY;
struct tagKSSPLAY {
  KSS *kss;

  uint8_t *main_data;
  uint8_t *bank_data;

  VM *vm;

  uint32_t rate;
  uint32_t nch;
  uint32_t bps;

  uint32_t step;
  uint32_t step_rest;
  uint32_t step_left;
  int32_t step_over; /* KSS-X : cycles exécutés en trop la fois d'avant */

  int32_t master_volume;
  int32_t device_volume[EDSC_MAX];
  uint32_t device_mute[EDSC_MAX];
  int32_t device_pan[EDSC_MAX];
  uint32_t device_type[EDSC_MAX];
  FIR *device_fir[2][EDSC_MAX];
  RCF *rcf[2];
  DCF *dcf[2];
  uint32_t lastout[2];

  uint32_t fade;
  uint32_t fade_step;
  uint32_t fade_flag;
  uint32_t silent;
  uint32_t silent_limit;
  int32_t decoded_length;

  uint32_t cpu_speed; /* 0: AutoDetect, 1...N: x1 ... xN */
  uint32_t vsync_freq;

  int scc_disable;
  int opll_stereo;

  uint32_t opl4_disable;

  ROUTER *router;           /* KSS-X : voir kssroute.h */
  uint32_t channel_mask[ROUTE_DEVICES]; /* PSG, SCC, OPLL, OPL, MoonSound FM et Wave : ce que l'utilisateur a coupe */

  VGM_STATE vgm;            /* KSS-X : voir vgm.h */
};

/**
 * psg[0-2]: SQUARE CH 1-3
 *
 * scc[0-4]: WAVE CH 1-5
 *
 * opll[0-8]: FM CH 1-9
 * opll[9]  : Bass Drum
 * opll[10] : Hi-Hat
 * opll[11] : Snare
 * opll[12] : Tom
 * opll[13] : Cymbal
 * opll[14] : DAC (Not supported yet)
 *
 * opl[0-8]: FM CH 1-9
 * opl[9]  : Bass Drum (Not supported yet)
 * opl[10] : Hi-Hat (Not supported yet)
 * opl[11] : Snare (Not supported yet)
 * opl[12] : Tom (Not supported yet)
 * opl[13] : Cymbal (Not supported yet)
 * opl[14] : ADPCM
 *
 * sng[0-2] :SQUARE CH 1-3
 * sng[3]   :NOISE
 *
 * dac[0]: 1-bit DAC
 * dac[1]: SCC 8-bit DAC
 *
 * opl4[0]: MoonSound FM left
 * opl4[1]: MoonSound FM right
 * opl4[2]: MoonSound wave left
 * opl4[3]: MoonSound wave right
 */
typedef struct tagKSSPLAY_PER_CH_OUT {
  int16_t psg[3];
  int16_t scc[5];
  int16_t opll[15];
  int16_t opl[15];
  int16_t sng[4];
  int16_t dac[2];
  int16_t opl4[4];
} KSSPLAY_PER_CH_OUT;

enum { KSSPLAY_FADE_NONE = 0, KSSPLAY_FADE_OUT = 1, KSSPLAY_FADE_END = 2 };

/* Create KSSPLAY object */
KSSPLAY *KSSPLAY_new(uint32_t rate, uint32_t nch, uint32_t bps);

/* Set KSS data to KSSPLAY object */
int KSSPLAY_set_data(KSSPLAY *, KSS *kss);

/* Reset KSSPLAY object */
/* cpu_speed = 0:auto 1:3.58MHz 2:7.16MHz ... */
/* scc_type = 0:auto 1: standard 2:enhanced */
void KSSPLAY_reset(KSSPLAY *, uint32_t song, uint32_t cpu_speed);

/* Calcurate wave samples as int16 array */
void KSSPLAY_calc(KSSPLAY *, int16_t *buf, uint32_t length);

/* KSS-X : avance de length échantillons sans calculer le son, pour se déplacer dans un morceau. Il en reste à calculer vraiment
   KSSPLAY_WARM_UP secondes avant l'arrivée, pour que les notes tenues en soient au bon point de leur enveloppe. */
#define KSSPLAY_WARM_UP 2
void KSSPLAY_skip(KSSPLAY *kssplay, uint32_t length);

/* Calcurate samples internally. No output is generated. */
void KSSPLAY_calc_silent(KSSPLAY *, uint32_t length);

/**
 * Calcurate wave samples as a sequence of KSSPLAY_PER_CH_OUT struct.
 * This function generates raw wave samples. All volume and filter settings are ignored.
 */
void KSSPLAY_calc_per_ch(KSSPLAY *kssplay, KSSPLAY_PER_CH_OUT *per_ch_out, uint32_t length);

/* The MoonSound voices behind opl4[] in the last sample made by KSSPLAY_calc_per_ch: FM 0-17 then wave 0-23,
   left and right for each, on the same 16-bit scale. Returns 0, leaving out untouched, when all are silent. */
int KSSPLAY_get_opl4_voices(KSSPLAY *kssplay, float out[84]);

/* MoonSound (OPL4) wave ROM: YRW801, 2MB. It is not part of libkss and has to be supplied by the host.
   It is optional: without it, the FM part and the samples a song uploads to the RAM still play.
   The data is copied. Both return 0 on success. */
int KSSPLAY_set_opl4_rom(KSSPLAY *, const uint8_t *data, uint32_t size);
int KSSPLAY_load_opl4_rom(KSSPLAY *, const char *filename);

/* Plug (1, default) or unplug (0) the MoonSound. To be called before KSSPLAY_reset. */
void KSSPLAY_set_opl4_enable(KSSPLAY *, int enable);

/* KSS-X : les notes d'une piste, jouees avec le son d'une autre. Voir kssroute.h. NULL : aucune.
   Seul KSSPLAY_calc_per_ch en tient compte. Garde d'un morceau a l'autre. */
void KSSPLAY_set_routes(KSSPLAY *kssplay, const ROUTES *routes);

/* Pour les appareils MIDI : voir ROUTER_take_events et ROUTER_resume_midi */
int KSSPLAY_take_midi(KSSPLAY *kssplay, ROUTE_EVENT *out, int max);
void KSSPLAY_resume_midi(KSSPLAY *kssplay);

/* La note que le morceau demande a une piste, en Hz, 0 si elle se tait. level : de 0 a 1 */
float KSSPLAY_get_note(KSSPLAY *kssplay, int track, float *level);

/* Voir ROUTE_drum_levels */
void KSSPLAY_get_drums(KSSPLAY *kssplay, float level[ROUTE_DRUMS]);

/* Voir ROUTER_noise_levels */
void KSSPLAY_get_noise_drums(KSSPLAY *kssplay, float level[ROUTE_DRUMS]);

/* 1 : la ROM d'ondes est la, donc ses instruments aussi */
int KSSPLAY_has_opl4_rom(KSSPLAY *kssplay);

/* L'instrument que joue une piste FM : voir ROUTE_read_instrument */
int KSSPLAY_get_instrument(KSSPLAY *kssplay, int track, ROUTE_SOUND *sound, int *nearest);

/* Les samples MoonSound du morceau. used : 1 pour chacun de ceux qu'il a deja joues, sur 512. Renvoie leur nombre */
int KSSPLAY_get_samples(KSSPLAY *kssplay, uint8_t used[512]);

/* Un de ces samples, a 44100 Hz. out : NULL pour sa seule longueur. loop : debut de la boucle, qui va jusqu'a la fin */
int KSSPLAY_read_sample(KSSPLAY *kssplay, int number, int16_t *out, int max, int *loop);

/* Delete KSSPLAY object */
void KSSPLAY_delete(KSSPLAY *);

/* Start fadeout */
void KSSPLAY_fade_start(KSSPLAY *kssplay, uint32_t fade_time);

/* Stop fadeout */
void KSSPLAY_fade_stop(KSSPLAY *kssplay);

int KSSPLAY_read_memory(KSSPLAY *kssplay, uint32_t address);

int KSSPLAY_get_loop_count(KSSPLAY *kssplay);
int KSSPLAY_get_stop_flag(KSSPLAY *kssplay);
int KSSPLAY_get_fade_flag(KSSPLAY *kssplay);

void KSSPLAY_set_rcf(KSSPLAY *kssplay, uint32_t r, uint32_t c);
void KSSPLAY_set_opll_patch(KSSPLAY *kssplay, uint8_t *illdata);
void KSSPLAY_set_cpu_speed(KSSPLAY *kssplay, uint32_t cpu_speed);
void KSSPLAY_set_device_lpf(KSSPLAY *kssplay, uint32_t device, uint32_t cutoff);
void KSSPLAY_set_device_mute(KSSPLAY *kssplay, uint32_t devnum, uint32_t mute);
void KSSPLAY_set_device_pan(KSSPLAY *kssplay, uint32_t devnum, int32_t pan);
void KSSPLAY_set_channel_pan(KSSPLAY *kssplay, uint32_t device, uint32_t ch, uint32_t pan);
void KSSPLAY_set_device_quality(KSSPLAY *kssplay, uint32_t device, uint32_t quality);
void KSSPLAY_set_device_volume(KSSPLAY *kssplay, uint32_t devnum, int32_t vol);
void KSSPLAY_set_master_volume(KSSPLAY *kssplay, int32_t vol);
void KSSPLAY_set_device_mute(KSSPLAY *kssplay, uint32_t devnum, uint32_t mute);
void KSSPLAY_set_channel_mask(KSSPLAY *kssplay, uint32_t device, uint32_t mask);
void KSSPLAY_set_device_type(KSSPLAY *kssplay, uint32_t devnum, uint32_t type);
void KSSPLAY_set_silent_limit(KSSPLAY *kssplay, uint32_t time_in_ms);

void KSSPLAY_set_iowrite_handler(KSSPLAY *kssplay, void *context, void (*handler)(void *context, uint32_t a, uint32_t d));
void KSSPLAY_set_memwrite_handler(KSSPLAY *kssplay, void *context, void (*handler)(void *context, uint32_t a, uint32_t d));

uint32_t KSSPLAY_get_device_volume(KSSPLAY *kssplay, uint32_t devnum);
void KSSPLAY_get_MGStext(KSSPLAY *kssplay, char *buf, int max);

#ifdef __cplusplus
}
#endif
#endif
