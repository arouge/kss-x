/*
 * opl4.h - YMF278B (OPL4) as found on the MoonSound cartridge, for libkss.
 * Plain C interface around ymfm (C++, BSD 3-Clause, see modules/ymfm).
 */
#ifndef _KSS_OPL4_H_
#define _KSS_OPL4_H_

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define OPL4_ROM_SIZE 0x200000 /* YRW801: 2MB at 000000H */
#define OPL4_RAM_SIZE 0x200000 /* sample RAM: up to 2MB at 200000H */

/* ch_out[] */
enum { OPL4_FM_L = 0, OPL4_FM_R = 1, OPL4_WAVE_L = 2, OPL4_WAVE_R = 3 };

typedef struct tagOPL4 {
  int16_t ch_out[4]; /* last output: FM left/right, wave left/right */
  uint32_t fm_mask;   /* bit n: FM channel n (0-17) is muted */
  uint32_t wave_mask; /* bit n: wave channel n (0-23) is muted */
  uint32_t active;    /* 0 until the program writes to the chip: nothing is computed until then */
  uint8_t wave_adr;   /* latched wave register number */
  uint32_t fm_adr;    /* latched FM register number (0-511) */
  uint8_t fm_reg[512];   /* last values written */
  uint8_t wave_reg[256];
  void *impl;
} OPL4;

OPL4 *OPL4_new(uint32_t rate);
void OPL4_delete(OPL4 *opl4);

/* Reset the chip and clear the sample RAM. The ROM and the masks are kept. */
void OPL4_reset(OPL4 *opl4);

/* Copy the wave ROM (at most OPL4_ROM_SIZE bytes). data=NULL removes it. Returns 0 on success.
   Without ROM, the FM part and the samples uploaded to RAM still work. */
int OPL4_set_rom(OPL4 *opl4, const uint8_t *data, uint32_t size);

/* KSS-X */
/* Un bloc de samples d'un VGM, dans la RAM ou à la place de la ROM */
void OPL4_load(OPL4 *opl4, int ram, uint32_t start, const uint8_t *data, uint32_t size);
int OPL4_has_rom(const OPL4 *opl4);
int OPL4_copy_rom(OPL4 *to, const OPL4 *from); /* 0 : tout va bien */

/* C4H-C7H: FM, 7EH-7FH: wave */
void OPL4_writeIO(OPL4 *opl4, uint32_t port, uint32_t data);
uint32_t OPL4_readIO(OPL4 *opl4, uint32_t port);

/* Compute one sample at the output rate, into ch_out. */
void OPL4_calc(OPL4 *opl4);

/* The last sample again, voice by voice: FM 0-17 then wave 0-23, left and right for each. Same scale as ch_out,
   but neither rounded nor clipped. Masked voices are silent. Call it after OPL4_calc. */
#define OPL4_VOICES 42
void OPL4_voices(OPL4 *opl4, float out[OPL4_VOICES * 2]);

/* KSS-X : un sample (0-511), ROM ou RAM. Renvoie sa longueur, et l'ecrit s'il y a out. loop : debut de la boucle, qui va
   jusqu'a la fin */
int OPL4_read_sample(OPL4 *opl4, int number, int16_t *out, int max, int *loop);

/* KSS-X : attenuation de l'enveloppe du dernier operateur d'une voie FM (0-17), sans son volume. 0 a 1023, par 0,09375 dB */
int OPL4_fm_envelope(const OPL4 *opl4, int channel);
int OPL4_wave_envelope(const OPL4 *opl4, int channel); /* de meme, pour une voie d'ondes (0-23) */

/* out=NULL returns the size. The state only holds the part of the RAM that was written. */
int OPL4_save_state(OPL4 *opl4, uint8_t *out);
/* Returns the number of bytes read. */
int OPL4_load_state(OPL4 *opl4, const uint8_t *in, int size);

#ifdef __cplusplus
}
#endif

#endif
