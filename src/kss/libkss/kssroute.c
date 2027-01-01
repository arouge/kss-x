/*
 * kssroute.c - KSS-X : les notes d'une piste, jouées avec le son d'une autre. Voir kssroute.h.
 */
#include "kssroute.h"
#include "kssyrw801.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define CLOCK 3579545.0f
#define FM_RATE (CLOCK / 72)          /* OPLL et OPL */
#define MOON_RATE (33868800.0f / 684) /* MoonSound FM */
#define STEP 32                       /* échantillons entre deux lectures des registres : 0,7 ms */
#define DAMP 8                        /* lectures pour faire taire une note FM : 6 ms */
#define DEVICES ROUTE_DEVICES
enum { PSG_ = 0, SCC_, OPLL_, OPL_, MOON_, WAVE_, MIDI_, RHYTHM_, NOISE_ };

static const uint8_t kFirst[DEVICES + 1] = {ROUTE_PSG, ROUTE_SCC, ROUTE_OPLL, ROUTE_OPL, ROUTE_MOON, ROUTE_WAVE, ROUTE_MIDI, ROUTE_RHYTHM, ROUTE_NOISE, ROUTE_TRACKS};
#define MOST_EVENTS 1024
static const float kWaveLevel = 3000.0f; /* un sample à fond, à côté des autres voies */
static const uint8_t kOperator[9] = {0, 1, 2, 8, 9, 10, 16, 17, 18}; /* OPL : premier opérateur de chaque voie */

/* Ce que joue une piste de départ */
typedef struct {
  float hz, gain;       /* note en cours */
  int on;               /* la note est tenue */
  uint32_t attack;      /* change à chaque nouvelle note */
  float lastHz;         /* dernière lecture : une note écrite en deux fois ne compte qu'une fois complète */
  uint32_t still;       /* lectures depuis le dernier changement de hauteur */
  uint32_t rising;      /* lectures depuis l'attaque, tant que le volume n'a fait que monter. 0 : il est redescendu */
  uint8_t keys;
  int doubt;       /* relectures d'un saut de hauteur en pleine note FM, tant qu'on n'y croit pas */
  int louder;      /* relectures d'un volume qui vient de bondir, avant d'y voir une nouvelle attaque */
  uint32_t since;  /* lectures depuis la dernière attaque */
} SOURCE;

/* Ce qu'on fait jouer à une piste d'arrivée */
typedef struct {
  float gain, want;     /* volume, adouci d'un échantillon à l'autre */
  int key;
  uint32_t attack;
  ROUTE_SOUND live;     /* custom 2 : l'instrument suivi */
  int program_like;     /* le même, dans la ROM d'ondes ; 0 : pas encore connu */
  int damp;             /* MoonSound FM : lectures avant l'attaque, le temps que la note d'avant se taise */
  /* MoonSound Wave */
  double pos, step;     /* dans le sample */
  int program;          /* instrument en cours sur la puce, ou 0 : le sample */
  int zone;
  /* MIDI */
  int note, bend, expression;
  int sound;            /* le dernier son demandé en suivant la piste de départ, 0 : aucun */
  uint32_t struck;      /* moment de la frappe, 0 : on sait déjà jusqu'où elle est montée */
  int first, peak;      /* sa force au départ, et la plus grande depuis */
  uint8_t swell[128];   /* ce que devient une note qui part à cette force, appris en écoutant. 0 : inconnu */
  uint32_t sent;        /* dernier changement de hauteur ou de volume : pas plus d'un toutes les 6 ms */
  float last, tail;     /* dernière valeur, et ce qu'il en reste après une nouvelle attaque : pas de clic */
} TARGET;

/* La rythmique de l'OPLL, ou le bruit du PSG : cinq percussions sur un seul câble. HH, CYM, TOM, SD, BD */
typedef struct {
  int ready;                  /* seen est à jour */
  uint8_t seen[ROUTE_DRUMS];
  float gain[ROUTE_DRUMS];    /* du dernier coup */
  int left[ROUTE_DRUMS];      /* lectures avant de relâcher la note ; 0 : relâchée */
  int note[ROUTE_DRUMS];      /* MIDI */
  int8_t voice[ROUTE_DRUMS];  /* voies d'ondes de la puce de rechange */
  uint32_t voices;            /* les mêmes, un bit chacune */
  int playing, age;           /* sur une piste qui n'a qu'une voie : la percussion en cours, et depuis combien de lectures */
  uint32_t noise;
  SOURCE hit;
} RHYTHM;

/* Le bruit d'une voie du PSG, suivi coup par coup */
typedef struct {
  float level, low, peak;  /* low : le plus bas depuis le coup, pour reconnaître le suivant */
  float hz, deep;          /* la note qui l'accompagne au moment du coup, et la plus grave ensuite */
  int age;                 /* lectures depuis le coup */
  int still, period;       /* depuis quand sa couleur ne bouge plus */
  int waiting;             /* un coup commence : lectures avant de le juger */
  int measured;            /* sa durée est connue */
  int kind;                /* le coup en cours dans la mémoire ci-dessous, -1 : aucun */
} NOISE_VOICE;

/* Ce qu'on a retenu d'une sorte de coup : même voie, même couleur, avec ou sans note */
typedef struct {
  uint16_t length; /* en lectures, jusqu'à un quart de sa force. 0 : jamais mesuré */
  uint8_t fall;    /* de combien sa note tombe, en demi-tons */
} NOISE_KIND;

typedef struct {
  uint32_t count;
  NOISE_VOICE voice[3];
  NOISE_KIND kind[3 * 64];
  int dark, middle;             /* coups sombres et moyens déjà entendus */
  uint8_t keys[ROUTE_DRUMS];    /* une frappe de plus à chaque coup, comme vm->drum_keys */
  float gain[ROUTE_DRUMS], glow[ROUTE_DRUMS];
} NOISE;

struct tagROUTER {
  uint32_t rate;
  float glide;                                 /* adoucissement du volume, par échantillon */
  ROUTES *pending;                             /* demandé par l'interface, pas encore pris */
  ROUTES now;                                  /* en service */
  int8_t from[ROUTE_TRACKS];
  uint32_t targets[DEVICES], moved[DEVICES];
  int any;
  uint32_t count;
  SOURCE source[ROUTE_TRACKS];
  TARGET target[ROUTE_TRACKS];
  float moon[84];
  /* les puces de rechange, créées au premier besoin */
  PSG *psg;
  SCC *scc;
  OPLL *opll;
  OPL *opl;
  RATE *opllRate, *oplRate;
  int16_t opllOut[14], oplOut[15];
  OPL4 *opl4;
  OPL4 *rom;     /* la vraie puce, si elle a sa ROM d'ondes */
  int hasRom;    /* la puce de rechange en a une copie */
  uint32_t chipWaves; /* voies d'ondes jouées par la puce de rechange */
  uint8_t moonReg[0x200];
  ROUTE_EVENT events[MOST_EVENTS];
  int eventCount;
  uint32_t clock;     /* échantillons depuis la dernière collecte */
  uint32_t steps;
  int resume;
  RHYTHM rhythm[2]; /* celle de l'OPLL, et le bruit du PSG */
  NOISE noise;
};

static int deviceOf(int track) {
  int d = 0;
  while (track >= kFirst[d + 1])
    d++;
  return d;
}

static int isDrums(int from) { return from == ROUTE_RHYTHM || from == ROUTE_NOISE; }

static RHYTHM *drumsTo(ROUTER *r, int track) { return r->rhythm + (r->from[track] == ROUTE_NOISE); }

static float fromDb(float db) { return db <= -90.0f ? 0.0f : powf(10.0f, db / 20.0f); }

/* ------------------------------------------------------------------------------------------------------------------
 * Hauteurs
 * --------------------------------------------------------------------------------------------------------------- */

/* Combien de fois le motif se répète dans l'onde du SCC : deux cycles sonnent une octave plus haut */
static int cyclesOf(const int8_t *wave) {
  int cycles, i;
  for (cycles = 16; cycles > 1; cycles /= 2) {
    const int length = 32 / cycles;
    for (i = 0; i < 32 && abs(wave[i] - wave[i % length]) <= 2; i++)
      ;
    if (i == 32)
      return cycles;
  }
  return 1;
}

static int isFlat(const int8_t *wave) {
  int i;
  for (i = 1; i < 32; i++)
    if (wave[i] != wave[0])
      return 0;
  return 1;
}

/* Multiples de fréquence des opérateurs, en demis */
static int multiple(int ml) {
  static const uint8_t table[16] = {1, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 20, 24, 24, 30, 30};
  return table[ml & 15];
}

static int common(int a, int b) {
  while (b) {
    int rest = a % b;
    a = b;
    b = rest;
  }
  return a;
}

/* ------------------------------------------------------------------------------------------------------------------
 * Lire les notes
 * --------------------------------------------------------------------------------------------------------------- */
typedef struct {
  float hz, gain;  /* gain : volume réel, enveloppe comprise */
  float velocity;  /* FM : le volume demandé, sans l'enveloppe */
  int on, fm, key; /* key : touche enfoncée (FM) */
  uint8_t keys;    /* FM : nombre de frappes */
} NOTE;

static void readPsg(const PSG *psg, int ch, NOTE *n) {
  const uint8_t *reg = psg->reg;
  const int period = reg[ch * 2] | (reg[ch * 2 + 1] & 15) << 8;
  const int shape = reg[13] & 15, envelope = reg[8 + ch] >> 4 & 1;
  float buzz = 0.0f;

  if (envelope && (shape == 8 || shape == 12 || (shape & 11) == 10)) {
    const int p = reg[11] | reg[12] << 8;
    buzz = CLOCK / 512 / (p ? p : 1) / ((shape & 11) == 10 ? 2 : 1);
    if (buzz < 25.0f || buzz > 12000.0f)
      buzz = 0.0f;
  }
  if (!(reg[7] >> ch & 1) && period > 8)
    n->hz = CLOCK / 32 / period;
  else if (reg[7] >> ch & 1 && reg[7] >> (ch + 3) & 1)
    n->hz = buzz; /* l'enveloppe est assez rapide pour devenir une note */

  if (buzz > 0.0f)
    n->gain = 0.5f;
  else
    n->gain = psg->voltbl[envelope ? psg->env_ptr & 31 : (reg[8 + ch] & 15) << 1] / 255.0f;
}

/* Le bruit d'une voie, de 0 à 1. hz : la note qui passe par la même voie, 0 s'il n'y en a pas */
static float noiseLevel(const PSG *psg, int ch, float *hz) {
  NOTE n = {0};
  readPsg(psg, ch, &n);
  if (hz)
    *hz = psg->reg[7] >> ch & 1 ? 0.0f : n.hz;
  return psg->reg[7] >> (ch + 3) & 1 ? 0.0f : n.gain;
}

static void readSng(const SNG *sng, int ch, NOTE *n) {
  if (sng->freq[ch] > 8 && sng->volume[ch] < 15) {
    n->hz = CLOCK / 32 / sng->freq[ch];
    n->gain = fromDb(-2.0f * sng->volume[ch]);
  }
}

static void readScc(const SCC *scc, int ch, NOTE *n) {
  float sum = 0.0f, mean = 0.0f;
  int i;
  if (!(scc->ch_enable >> ch & 1) || !scc->volume[ch] || scc->freq[ch] <= 8 || isFlat(scc->wave[ch]))
    return;
  for (i = 0; i < 32; i++)
    mean += scc->wave[ch][i] / 32.0f;
  for (i = 0; i < 32; i++)
    sum += (scc->wave[ch][i] - mean) * (scc->wave[ch][i] - mean);
  sum = sqrtf(sum / 32) / 64; /* une onde discrète reste discrète */
  n->hz = CLOCK / 32 / (scc->freq[ch] + 1) * cyclesOf(scc->wave[ch]);
  n->gain = scc->volume[ch] / 15.0f * (sum > 1.0f ? 1.0f : sum);
}

/* Ce qu'on entend d'un opérateur de l'OPLL : son volume et son enveloppe, par pas de 0,375 dB */
static float opllLevel(const OPLL_SLOT *slot) {
  const int down = slot->eg_out + slot->tll;
  return down >= 124 ? 0.0f : fromDb(down * -0.375f);
}

static void readOpll(const OPLL *opll, int ch, NOTE *n) {
  const int high = opll->reg[0x20 + ch], fnum = opll->reg[0x10 + ch] | (high & 1) << 8;
  const OPLL_SLOT *mod = &opll->slot[ch * 2], *car = mod + 1;
  n->fm = 1;
  if (opll->patch_number[ch] > 15)
    return; /* batterie */
  n->hz = fnum * FM_RATE / (1 << (19 - (high >> 1 & 7))) * common(multiple(mod->patch->ML), multiple(car->patch->ML)) / 2;
  n->key = high >> 4 & 1;
  n->velocity = fromDb(-3.0f * (opll->reg[0x30 + ch] & 15));
  n->gain = opllLevel(car);
}

/* Les opérateurs qu'on entend, d'après le branchement ; les autres ne font que moduler */
static int carriers(int four, int c0, int c3) {
  if (!four)
    return c0 & 1 ? 3 : 2;
  return c0 & 1 ? (c3 & 1 ? 13 : 9) : (c3 & 1 ? 10 : 8);
}

static void readOpl(const OPL *opl, int ch, NOTE *n) {
  const int high = opl->reg[0xB0 + ch], fnum = opl->reg[0xA0 + ch] | (high & 3) << 8;
  const OPL_SLOT *mod = &opl->slot[ch * 2], *car = mod + 1;
  n->fm = 1;
  if (opl->rhythm_mode && ch >= 6)
    return;
  n->hz = fnum * FM_RATE / (1 << (20 - (high >> 2 & 7))) * common(multiple(mod->patch->ML), multiple(car->patch->ML)) / 2;
  n->key = high >> 5 & 1;
  n->velocity = fromDb(car->patch->TL * -0.75f);
  n->gain = car->eg_out + car->tll >= 0x1f0 ? 0.0f : fromDb((car->eg_out + car->tll) * -0.1875f); /* pas de 0,1875 dB */
}

static int isFourOp(const uint8_t *all, int ch) {
  return ch % 9 < 6 && all[0x105] & 1 && all[0x104] >> (ch % 9 % 3 + (ch < 9 ? 0 : 3)) & 1;
}

static void readMoon(const OPL4 *opl4, int ch, NOTE *n) {
  const uint8_t *all = opl4->fm_reg, *reg = all + (ch < 9 ? 0 : 0x100);
  const int c = ch % 9, op = kOperator[c], high = reg[0xB0 + c], fnum = reg[0xA0 + c] | (high & 3) << 8;
  const int four = isFourOp(all, ch);
  int multiples = common(multiple(reg[0x20 + op]), multiple(reg[0x23 + op])), last = op + 3;
  n->fm = 1;
  if (!opl4->active || (four && c >= 3) || (ch >= 6 && ch < 9 && all[0xBD] & 0x20))
    return;
  if (four) {
    const int next = kOperator[c + 3];
    multiples = common(multiples, common(multiple(reg[0x20 + next]), multiple(reg[0x23 + next])));
    last = next + 3;
  }
  n->hz = fnum * MOON_RATE / (1 << (20 - (high >> 2 & 7))) * multiples / 2;
  n->key = high >> 5 & 1;
  n->velocity = fromDb((reg[0x40 + last] & 63) * -0.75f);
  n->gain = n->velocity * fromDb(OPL4_fm_envelope(opl4, four ? ch + 3 : ch) * -0.09375f);
}

/* Ressemblance du son avec lui-même, décalé : le premier décalage qui le superpose est sa période */
float ROUTE_pitch(const float *data, int length, int loop, float rate) {
  enum { SPAN = 3000, LONGEST = 1100, SHORTEST = 12, NEED = SPAN + LONGEST + 1 };
  float like[LONGEST + 1], best = 0.0f, mean = 0.0f, hz = 0.0f, *x;
  int i, lag, skip;
  if (length < 4 || !(x = malloc(NEED * sizeof(float))))
    return 0.0f;
  if (loop >= length - 3)
    loop = length < NEED ? 0 : length; /* trop court et sans boucle : on le répète */
  skip = length > NEED ? length - NEED : 0;
  if (skip > length / 5)
    skip = length / 5; /* après l'attaque */
  for (i = 0; i < NEED; i++) {
    int at = skip + i;
    if (at >= length)
      at = loop + (at - loop) % (length - loop);
    x[i] = data[at];
    mean += x[i] / NEED;
  }
  for (i = 0; i < NEED; i++)
    x[i] -= mean;
  for (lag = SHORTEST - 1; lag <= LONGEST; lag++) {
    float both = 0.0f, a = 1e-9f, b = 1e-9f;
    for (i = 0; i < SPAN; i++) {
      both += x[i] * x[i + lag];
      a += x[i] * x[i];
      b += x[i + lag] * x[i + lag];
    }
    like[lag] = both / sqrtf(a * b);
  }
  /* Le début de la courbe est toujours haut : on attend qu'elle soit descendue */
  for (lag = SHORTEST; lag < LONGEST && like[lag] > 0.5f && like[lag] <= like[lag - 1]; lag++)
    ;
  for (i = lag; i <= LONGEST; i++)
    if (like[i] > best)
      best = like[i];
  if (best >= 0.6f)
    for (; lag < LONGEST; lag++)
      if (like[lag] > best * 0.93f && like[lag] >= like[lag - 1] && like[lag] >= like[lag + 1]) {
        const float bend = like[lag - 1] - 2 * like[lag] + like[lag + 1];
        hz = rate / (lag + (bend < -1e-9f ? (like[lag - 1] - like[lag + 1]) / 2 / bend : 0.0f));
        break;
      }
  free(x);
  return hz;
}

/* La note d'un sample que le morceau a déposé en mémoire. Mesurée une fois, puis retenue tant qu'il ne change pas. */
static float ramPitch(VM *vm, int number) {
  int16_t start[16];
  int loop = 0, i, length = OPL4_read_sample(vm->opl4, number, start, 16, &loop);
  uint32_t sign = 2166136261u ^ (uint32_t)length ^ (uint32_t)loop << 16;
  float hz = 0.0f, *data;
  int16_t *raw;
  for (i = 0; i < 16 && i < length; i++)
    sign = (sign ^ (uint16_t)start[i]) * 16777619u;
  sign |= 1;
  if (vm->wave_sign[number - 384] == sign)
    return vm->wave_hz[number - 384];
  raw = malloc(length * sizeof(int16_t));
  data = malloc(length * sizeof(float));
  if (raw && data) {
    OPL4_read_sample(vm->opl4, number, raw, length, &loop);
    for (i = 0; i < length; i++)
      data[i] = raw[i] / 32768.0f;
    hz = ROUTE_pitch(data, length, loop, 44100.0f);
  }
  free(raw);
  free(data);
  vm->wave_hz[number - 384] = hz;
  vm->wave_sign[number - 384] = sign;
  return hz;
}

static void readWave(VM *vm, int ch, NOTE *n) {
  const OPL4 *opl4 = vm->opl4;
  const uint8_t *reg = opl4->wave_reg;
  const int low = reg[0x20 + ch], high = reg[0x38 + ch], number = (low & 1) << 8 | reg[0x08 + ch];
  const int fnum = (high & 7) << 7 | low >> 1, octave = (high >> 4 ^ 8) - 8;
  const float speed = ldexpf(1.0f + fnum / 1024.0f, octave); /* 2 : la vitesse d'enregistrement, 44100 Hz */
  n->fm = 1;
  if (!opl4->active || !vm->wave_used[number])
    return;
  if (number >= 384)
    n->hz = ramPitch(vm, number) * speed / 2;
  else if (kTuning[number] > -32768)
    n->hz = 261.6256f * speed * exp2f(8.0f - ((60 << 7) + kTuning[number]) / 1536.0f);
  n->key = reg[0x68 + ch] >> 7;
  n->velocity = fromDb((reg[0x50 + ch] >> 1) * -0.375f);
  n->gain = n->velocity * fromDb(OPL4_wave_envelope(opl4, ch) * -0.09375f);
}

void ROUTE_drum_levels(const VM *vm, float level[ROUTE_DRUMS]) {
  static const uint8_t slot[ROUTE_DRUMS] = {14, 17, 16, 15, 13};
  int i;
  for (i = 0; i < ROUTE_DRUMS; i++) {
    level[i] = vm->opll->reg[0x0e] & 0x20 ? opllLevel(&vm->opll->slot[slot[i]]) : 0.0f;
  }
}

static void readNote(VM *vm, int sega, int track, NOTE *n) {
  const int d = deviceOf(track), ch = track - kFirst[d];
  int voice;
  memset(n, 0, sizeof(*n));
  switch (d) {
  case PSG_:
    if (sega)
      readSng(vm->sng, ch, n);
    else
      readPsg(vm->psg, ch, n);
    break;
  case SCC_:
    readScc(vm->scc, ch, n);
    break;
  case OPLL_:
    readOpll(vm->opll, ch, n);
    break;
  case OPL_:
    readOpl(vm->opl, ch, n);
    break;
  case MOON_:
    readMoon(vm->opl4, ch, n);
    break;
  case WAVE_:
    readWave(vm, ch, n);
    break;
  case NOISE_:
    for (voice = 0; voice < 3 && !sega; voice++) {
      const float level = noiseLevel(vm->psg, voice, NULL);
      n->gain = level > n->gain ? level : n->gain;
    }
    return;
  case RHYTHM_: { /* du bruit : un niveau, pas de note */
    float level[ROUTE_DRUMS];
    int i;
    ROUTE_drum_levels(vm, level);
    for (i = 0; i < ROUTE_DRUMS; i++)
      n->gain = level[i] > n->gain ? level[i] : n->gain;
    return;
  }
  }
  if (n->fm)
    n->keys = vm->fm_keys[track - ROUTE_OPLL];
  if (d <= OPL_)
    n->hz *= vm->tune[d]; /* un VGM d'une autre machine */
  if (n->hz < 8.0f || n->hz > 14000.0f)
    n->hz = 0.0f;
  n->on = n->hz > 0.0f && n->gain > 0.001f;
}

float ROUTE_note(VM *vm, int sega, int track, float *level) {
  NOTE n;
  if (track < 0 || track >= ROUTE_TRACKS)
    return 0.0f;
  readNote(vm, sega, track, &n);
  if (level)
    *level = n.on || isDrums(track) ? n.gain : 0.0f;
  return n.on ? n.hz : 0.0f;
}

#define SWELL 3530 /* 80 ms : au-delà, un volume qui remonte est une nouvelle attaque */

/* Une nouvelle note, une note tenue ou un silence ? Le PSG et le SCC ne le disent pas : on le déduit. */
#define DOUBT 176 /* 4 ms */
#define FRAME 1000 /* 23 ms : la hauteur à une image, le volume à la suivante, c'est la même note */

/* toFm : la destination est une puce FM (elle refait tout, même les à-coups) ou un appareil MIDI */
static void follow(SOURCE *s, const NOTE *n, int toFm, int midi) {
  /* La hauteur FM s'écrit dans deux registres. Quand un vibrato passe de l'un à l'autre, on lit une octave à côté, ou
     rien, le temps de la deuxième écriture : tant que la note n'est pas refrappée, un saut doit durer pour être cru */
  if (n->fm && (midi || !toFm) && s->on && n->key && n->keys == s->keys && s->hz > 0.0f &&
      (n->hz <= 0.0f || fabsf(12.0f * log2f(n->hz / s->hz)) > 0.7f)) {
    if (s->doubt * STEP < DOUBT) {
      s->doubt++;
      s->gain = toFm ? n->velocity : n->gain;
      return;
    }
  } else
    s->doubt = 0;
  if (n->fm && toFm) {
    if (n->keys != s->keys)
      s->attack++;
    s->keys = n->keys;
    s->on = n->key && n->hz > 0.0f;
    if (s->on) {
      s->hz = n->hz;
      s->gain = n->velocity;
    }
    return;
  }
  if (n->fm && s->on && n->key && n->keys != s->keys)
    s->attack++; /* vers un sample : il repart du début */
  s->keys = n->keys;
  if (!n->on) {
    s->on = 0;
    s->lastHz = 0.0f;
    return;
  }
  /* La hauteur s'écrit en deux fois : on attend de la relire identique */
  if (fabsf(n->hz - s->lastHz) > n->hz * 0.0001f) {
    s->lastHz = n->hz;
    if (s->on && !s->louder)
      s->gain = n->gain;
    return;
  }
  if (!s->on) {
    s->on = 1;
    s->attack++;
    s->still = 1000;
    s->rising = 1;
    s->since = 0;
    s->louder = 0;
  } else {
    const uint32_t attack = s->attack;
    const int moved = fabsf(n->hz - s->hz) > n->hz * 0.0001f;
    if (s->since < 100000)
      s->since++;
    if (s->rising)
      s->rising = n->gain < s->gain * 0.99f || s->rising * STEP > SWELL ? 0 : s->rising + 1;
    if (s->still < 1000)
      s->still++;
    if (fabsf(n->hz - s->hz) > n->hz * 0.0001f) {
      const float jump = fabsf(12.0f * log2f(n->hz / s->hz));
      /* Glissés et arpèges rapides s'enchaînent sans refrapper la note */
      if (jump > 0.7f && s->still * STEP > 1800)
        s->attack++;
      s->still = 0;
    }
    /* Le volume qui finit de monter après l'attaque, marche par marche, ce n'est pas une autre note */
    if (s->attack == attack && n->gain > s->gain * 1.9f && n->gain > 0.2f && !s->rising && s->since * STEP > FRAME) {
      /* Beaucoup de morceaux écrivent le volume juste avant la hauteur : la refrapper tout de suite, ce serait
         rejouer l'ancienne note pendant 2 ms */
      if (!moved && ++s->louder * STEP < DOUBT)
        return;
      s->attack++;
    }
    s->louder = 0;
    if (s->attack != attack) {
      s->rising = 1;
      s->since = 0;
    }
  }
  s->hz = n->hz;
  s->gain = n->gain;
}

/* ------------------------------------------------------------------------------------------------------------------
 * Jouer les notes
 * --------------------------------------------------------------------------------------------------------------- */

/* Quand le morceau n'a rien programmé sur la piste d'arrivée : des ondes simples, ou les instruments de l'OPLL. */
void ROUTE_default_wave(int ch, int8_t wave[32]) {
  int i;
  for (i = 0; i < 32; i++) {
    const float x = (i + 0.5f) / 32, turn = 6.2831853f * x;
    float v = 0.0f;
    switch (ch) {
    case 0: v = sinf(turn) * 0.8f + sinf(turn * 2) * 0.3f; break;             /* douce */
    case 1: v = 1.0f - 4.0f * fabsf(x - 0.5f); break;                         /* triangle */
    case 2: v = 1.0f - 2.0f * x; break;                                       /* dent de scie */
    case 3: v = x < 0.25f ? 0.9f : -0.5f; break;                              /* carré étroit */
    default: v = (sinf(turn) + sinf(turn * 2) + sinf(turn * 4)) * 0.45f; break; /* orgue */
    }
    wave[i] = (int8_t)(v > 1.0f ? 127 : v < -1.0f ? -127 : v * 127);
  }
}

static void playPsg(PSG *psg, int ch, const SOURCE *s) {
  int period = (int)lroundf(CLOCK / 32 / s->hz);
  period = period < 1 ? 1 : period > 4095 ? 4095 : period;
  if (psg->freq[ch] == period)
    return;
  PSG_writeReg(psg, ch * 2, period & 255);
  PSG_writeReg(psg, ch * 2 + 1, period >> 8);
}

static void playScc(SCC *scc, const SCC *real, int ch, const ROUTE_SOUND *sound, const SOURCE *s) {
  int period;
  if (sound->custom)
    memcpy(scc->wave[ch], sound->wave, 32);
  else if (!isFlat(real->wave[ch]))
    memcpy(scc->wave[ch], real->wave[ch], 32);
  else
    ROUTE_default_wave(ch, scc->wave[ch]);
  period = (int)lroundf(CLOCK / 32 / s->hz * cyclesOf(scc->wave[ch])) - 1;
  period = period < 9 ? 9 : period > 4095 ? 4095 : period;
  if (scc->freq[ch] == (uint32_t)period)
    return;
  SCC_writeReg(scc, 0xC0 + ch * 2, period & 255);
  SCC_writeReg(scc, 0xC1 + ch * 2, period >> 8);
}

static void opllWrite(OPLL *opll, int reg, int value) {
  if (opll->reg[reg] != value)
    OPLL_writeReg(opll, reg, value);
}

/* Les valeurs de ROUTE_SOUND sont celles de l'OPLL */
static void toPatch(const ROUTE_SOUND *sound, OPLL_PATCH patch[2]) {
  int i;
  memset(patch, 0, sizeof(OPLL_PATCH) * 2);
  for (i = 0; i < 2; i++) {
    const ROUTE_OPERATOR *o = sound->op + i;
    OPLL_PATCH *p = patch + i;
    p->AM = o->am & 1;
    p->PM = o->vib & 1;
    p->EG = o->sus & 1;
    p->KR = o->ksr & 1;
    p->ML = o->mult & 15;
    p->KL = o->ksl & 3;
    p->TL = i ? 0 : o->tl & 63; /* le volume vient de la piste de départ */
    p->AR = o->ar & 15;
    p->DR = o->dr & 15;
    p->SL = o->sl & 15;
    p->RR = o->rr & 15;
    p->WS = o->wave & 1;
  }
  patch[0].FB = sound->feedback & 7;
}

static void fromPatch(const OPLL_PATCH patch[2], ROUTE_SOUND *sound) {
  int i;
  for (i = 0; i < 2; i++) {
    const OPLL_PATCH *p = patch + i;
    const ROUTE_OPERATOR o = {(uint8_t)p->AM, (uint8_t)p->PM, (uint8_t)p->EG, (uint8_t)p->KR, (uint8_t)p->ML, (uint8_t)p->KL,
                              (uint8_t)(i ? 0 : p->TL), (uint8_t)p->AR, (uint8_t)p->DR, (uint8_t)p->SL, (uint8_t)p->RR, (uint8_t)p->WS};
    sound->op[i] = o;
  }
  sound->feedback = (uint8_t)patch[0].FB;
  sound->additive = 0;
}

void ROUTE_instrument(int number, ROUTE_SOUND *sound) {
  OPLL_PATCH patch[2] = {{0}, {0}};
  OPLL_getDefaultPatch(OPLL_2413_TONE, number < 1 ? 1 : number > 15 ? 15 : number, patch);
  fromPatch(patch, sound);
}

/* L'instrument de l'OPLL dont les réglages s'écartent le moins, en pesant ce qui s'entend le plus */
static int nearestTo(const ROUTE_SOUND *sound) {
  static ROUTE_SOUND known[15];
  static int ready;
  int i, best = 1;
  float least = 1e9f;
  if (!ready) {
    for (i = 0; i < 15; i++)
      ROUTE_instrument(i + 1, known + i);
    ready = 1;
  }
  for (i = 0; i < 15; i++) {
    const ROUTE_OPERATOR *a = sound->op, *b = known[i].op;
    const float harmonics = log2f((float)multiple(a[0].mult) / multiple(a[1].mult)) - log2f((float)multiple(b[0].mult) / multiple(b[1].mult));
    const float away = 2.0f * fabsf(harmonics) + abs(a[0].tl - b[0].tl) / 10.0f + abs(sound->feedback - known[i].feedback) / 3.0f +
                       abs(a[1].ar - b[1].ar) / 3.0f + abs(a[1].dr - b[1].dr) / 4.0f + abs(a[1].sl - b[1].sl) / 5.0f +
                       abs(a[0].ar - b[0].ar) / 6.0f + abs(a[0].dr - b[0].dr) / 6.0f + (a[1].sus != b[1].sus ? 3.0f : 0.0f);
    if (away < least) {
      least = away;
      best = i + 1;
    }
  }
  return best;
}

int ROUTE_program_like(int instrument) {
  /* violon, guitare, piano, flûte, clarinette, hautbois, trompette, orgue, cor, synthé, clavecin, vibraphone, basse
     synthé, contrebasse, guitare électrique */
  static const uint8_t program[15] = {41, 25, 1, 74, 72, 69, 57, 20, 61, 82, 7, 12, 39, 33, 28};
  return program[instrument < 1 ? 0 : instrument > 15 ? 14 : instrument - 1];
}

float ROUTE_note_of_tone(int tone) {
  if (tone < 0 || tone > 383 || kTuning[tone] == -32768)
    return 60.0f;
  return 60.0f + 12.0f * (8.0f - ((60 << 7) + kTuning[tone]) / 1536.0f);
}

int ROUTE_program_of_tone(int tone) {
  int program, z;
  if (tone < 0 || tone > 383)
    return 0;
  for (program = 1; program <= 128; program++) /* plusieurs se partagent un sample : le premier est l'instrument d'origine */
    for (z = kFirstZone[program - 1]; z < kFirstZone[program]; z++)
      if (kZones[z].tone == tone)
        return program;
  return kTuning[tone] == -32768 ? -1 : 0;
}

int ROUTE_read_instrument(const VM *vm, int track, ROUTE_SOUND *out, int *nearest) {
  static const uint8_t slope[4] = {0, 2, 1, 3};
  ROUTE_SOUND sound;
  int number = 0, i;
  memset(&sound, 0, sizeof(sound));
  if (track >= ROUTE_OPLL && track < ROUTE_OPL) {
    const int ch = track - ROUTE_OPLL;
    number = vm->opll->patch_number[ch];
    if (number > 15 || !vm->opll->slot[ch * 2 + 1].patch || !vm->opll->slot[ch * 2 + 1].patch->AR)
      return -1; /* batterie, ou rien de programmé */
    fromPatch(vm->opll->patch + number * 2, &sound);
  } else if (track >= ROUTE_OPL && track < ROUTE_WAVE) {
    const int moon = track >= ROUTE_MOON, voice = track - (moon ? ROUTE_MOON : ROUTE_OPL), bank = voice < 9 ? 0 : 0x100;
    const uint8_t *all = moon ? vm->opl4->fm_reg : vm->opl->reg;
    int ch = voice % 9;
    if (voice >= 6 && voice < 9 && all[0xBD] & 0x20)
      return -1;
    if (moon && isFourOp(all, voice) && ch < 3)
      ch += 3; /* 4 opérateurs : la paire qui finit le son */
    for (i = 0; i < 2; i++) {
      const uint8_t *reg = all + bank + kOperator[ch] + i * 3;
      const ROUTE_OPERATOR o = {reg[0x20] >> 7, reg[0x20] >> 6 & 1, reg[0x20] >> 5 & 1, reg[0x20] >> 4 & 1, reg[0x20] & 15,
                                slope[reg[0x40] >> 6], reg[0x40] & 63, reg[0x60] >> 4, reg[0x60] & 15, reg[0x80] >> 4,
                                reg[0x80] & 15, (uint8_t)(moon ? all[bank + 0xE0 + kOperator[ch] + i * 3] & 7 : 0)};
      sound.op[i] = o;
    }
    if (!sound.op[1].ar)
      return -1;
    sound.feedback = all[bank + 0xC0 + ch] >> 1 & 7;
    sound.additive = all[bank + 0xC0 + ch] & 1;
    if (!sound.additive) {
      sound.op[1].tl = 0; /* c'est le volume de la note */
    } else { /* seul l'écart entre les deux compte */
      const int least = sound.op[0].tl < sound.op[1].tl ? sound.op[0].tl : sound.op[1].tl;
      sound.op[0].tl -= least;
      sound.op[1].tl -= least;
    }
  } else {
    return -1;
  }
  if (nearest)
    *nearest = number ? number : nearestTo(&sound);
  if (out) {
    out->op[0] = sound.op[0];
    out->op[1] = sound.op[1];
    out->feedback = sound.feedback;
    out->additive = sound.additive;
  }
  return number;
}

static void playOpll(OPLL *opll, const OPLL *real, int ch, const ROUTE_SOUND *sound, const SOURCE *s, TARGET *t) {
  const int drums = real->reg[0x0e] & 0x20 && ch >= 6, own = (ch + 1) << 4;
  int inst = real->reg[0x30 + ch] >> 4, block, fnum, high;
  OPLL_PATCH patch[2];
  float base;
  /* Sur la puce de rechange, chaque voie a son propre instrument, au numéro de la voie + 1 : autant de sons
     personnels que de voies, là où la vraie puce n'en a qu'un */
  if (sound->custom) {
    toPatch(sound, patch);
  } else if (drums || (inst == 0 && real->reg[5] >> 4 == 0)) {
    memset(patch, 0, sizeof(patch));
    OPLL_getDefaultPatch(OPLL_2413_TONE, ch + 1, patch); /* rien de programmé : un instrument différent sur chaque voie */
  } else {
    memcpy(patch, real->patch + inst * 2, sizeof(patch));
  }
  patch[1].TL = patch[1].FB = 0; /* sans effet sur la porteuse, et pas toujours remplis */
  if (memcmp(opll->patch + (ch + 1) * 2, patch, sizeof(patch)) || opll->reg[0x30 + ch] != own) {
    OPLL_copyPatch(opll, (ch + 1) * 2, patch);
    OPLL_copyPatch(opll, (ch + 1) * 2 + 1, patch + 1);
    OPLL_writeReg(opll, 0x30 + ch, own); /* recalcule tout ce qui en dépend */
  }

  base = s->hz * 2 / common(multiple(opll->slot[ch * 2].patch->ML), multiple(opll->slot[ch * 2 + 1].patch->ML));
  for (block = 0; block < 7 && base * (1 << (19 - block)) / FM_RATE >= 511.5f; block++)
    ;
  fnum = (int)lroundf(base * (1 << (19 - block)) / FM_RATE);
  if (fnum > 511)
    fnum = 511;
  high = (real->reg[0x20 + ch] & 0x20) | block << 1 | fnum >> 8;
  if (t->key && t->attack != s->attack)
    OPLL_writeReg(opll, 0x20 + ch, high); /* relâche avant de refrapper */
  opllWrite(opll, 0x10 + ch, fnum & 255);
  opllWrite(opll, 0x20 + ch, high | 0x10);
}

/* OPL et MoonSound FM ont les mêmes registres */
typedef struct {
  OPL *opl;
  OPL4 *opl4;
  uint8_t *last;
} FMCHIP;

static void fmWrite(FMCHIP *chip, int reg, int value) {
  if (chip->last[reg] == value)
    return;
  if (chip->opl) {
    OPL_writeReg(chip->opl, reg, value); /* note lui-même la valeur */
  } else {
    OPL4_writeIO(chip->opl4, reg & 0x100 ? 0xC6 : 0xC4, reg & 0xff);
    OPL4_writeIO(chip->opl4, reg & 0x100 ? 0xC7 : 0xC5, value);
    chip->last[reg] = (uint8_t)value;
  }
}

/* Un son dans les registres de l'OPL : AM/MUL, KSL/TL, AR/DR, SL/RR et onde, pour deux opérateurs */
static void toVoice(const ROUTE_SOUND *sound, uint8_t voice[4][5], uint8_t link[2]) {
  static const uint8_t slope[4] = {0, 2, 1, 3}; /* 1,5 et 3 dB y sont échangés */
  int i;
  for (i = 0; i < 2; i++) {
    const ROUTE_OPERATOR *o = sound->op + i;
    voice[i][0] = (uint8_t)((o->am & 1) << 7 | (o->vib & 1) << 6 | (o->sus & 1) << 5 | (o->ksr & 1) << 4 | (o->mult & 15));
    voice[i][1] = (uint8_t)(slope[o->ksl & 3] << 6 | (o->tl & 63));
    voice[i][2] = (uint8_t)((o->ar & 15) << 4 | (o->dr & 15));
    voice[i][3] = (uint8_t)((o->sl & 15) << 4 | (o->rr & 15));
    voice[i][4] = o->wave & 7;
  }
  link[0] = (uint8_t)((sound->feedback & 7) << 1 | (sound->additive & 1));
}

/* damp : repartir du silence à chaque attaque, comme l'OPLL. real : les registres de la vraie puce. four : le son de cette voie utilise aussi les opérateurs de la voie + 3 */
static void playOpl(FMCHIP *chip, const uint8_t *real, int bank, int ch, int four, int ready, int fallback, float clock,
                    int damp, const ROUTE_SOUND *sound, const SOURCE *s, TARGET *t) {
  static const uint8_t group[5] = {0x20, 0x40, 0x60, 0x80, 0xE0};
  uint8_t voice[4][5], link[2] = {0, 0};
  int offset[4], count = four ? 4 : 2, i, g, heard, least = 63, multiples = 0, block, fnum, high;
  float base;

  for (i = 0; i < 4; i++)
    offset[i] = bank + kOperator[(ch + (i >> 1) * 3) % 9] + (i & 1) * 3;
  if (sound->custom || !ready || real[bank + 0x60 + kOperator[ch] + 3] >> 4 == 0) {
    ROUTE_SOUND plain;
    count = 2;
    four = 0;
    if (!sound->custom)
      ROUTE_instrument(fallback, &plain);
    toVoice(sound->custom ? sound : &plain, voice, link);
  } else {
    for (i = 0; i < count; i++)
      for (g = 0; g < 5; g++)
        voice[i][g] = real[group[g] + offset[i]];
    link[0] = real[bank + 0xC0 + ch];
    if (four)
      link[1] = real[bank + 0xC3 + ch];
  }

  /* Le volume vient de la piste de départ : ce son-ci joue à fond */
  heard = carriers(four, link[0], link[1]);

  /* Sur l'OPL et l'OPL4, une attaque part du volume où en est la note d'avant : une montée lente (AR) ne s'entendrait qu'à la
     première note. On fait donc d'abord taire l'ancienne. Et la puce ne voit une nouvelle note que si elle a eu le temps
     de voir l'ancienne relâchée : sinon, un son qui décroît s'efface peu à peu, note après note. */
  if (!t->key || t->attack != s->attack) {
    int slow = 0;
    for (i = 0; i < count; i++)
      slow |= damp && voice[i][2] >> 4 < 13;
    t->damp = slow ? DAMP : t->key && chip->opl4 ? 1 : 0;
    for (i = 0; slow && i < count; i++)
      fmWrite(chip, 0x80 + offset[i], chip->last[0x80 + offset[i]] | 15);
    if (t->damp) {
      fmWrite(chip, bank + 0xB0 + ch, chip->last[bank + 0xB0 + ch] & ~0x20);
      return;
    }
  }
  if (t->damp && --t->damp)
    return;
  for (i = 0; i < count; i++) {
    if (heard >> i & 1 && (voice[i][1] & 63) < least)
      least = voice[i][1] & 63;
    multiples = common(multiple(voice[i][0]), multiples);
  }
  for (i = 0; i < count; i++) {
    if (heard >> i & 1)
      voice[i][1] = (uint8_t)(voice[i][1] - least);
    for (g = 0; g < 5; g++)
      fmWrite(chip, group[g] + offset[i], voice[i][g]);
  }
  for (i = 0; i < (four ? 2 : 1); i++) {
    int value = link[i];
    if (chip->opl4 && !(real[0x105] & 1 && value & 0x30))
      value |= 0x30; /* au centre */
    fmWrite(chip, bank + 0xC0 + ch + i * 3, value);
  }

  base = s->hz * 2 / multiples;
  for (block = 0; block < 7 && base * (1 << (20 - block)) / clock >= 1023.5f; block++)
    ;
  fnum = (int)lroundf(base * (1 << (20 - block)) / clock);
  if (fnum > 1023)
    fnum = 1023;
  high = block << 2 | fnum >> 8;
  if (t->key && t->attack != s->attack)
    fmWrite(chip, bank + 0xB0 + ch, high);
  fmWrite(chip, bank + 0xA0 + ch, fnum & 255);
  fmWrite(chip, bank + 0xB0 + ch, high | 0x20);
}

/* Un son simple et doux, quand la piste n'a pas de sample : deux secondes de La, puis une boucle d'un cycle */
static const ROUTE_SAMPLE *plainSample(void) {
  enum { CYCLE = 200, CYCLES = 20 };
  static float data[CYCLE * CYCLES];
  static ROUTE_SAMPLE sample = {data, CYCLE * CYCLES, 44000.0f, 220.0f, CYCLE * (CYCLES - 1)};
  static int ready;
  if (!ready) {
    int i;
    for (i = 0; i < CYCLE * CYCLES; i++) {
      const float turn = 6.2831853f * i / CYCLE, bright = i < CYCLE * (CYCLES - 1) ? expf(-(float)(i / CYCLE) / 5) : expf(-19.0f / 5);
      data[i] = sinf(turn) * 0.55f + sinf(turn * 2) * 0.2f + sinf(turn * 3) * (0.05f + 0.15f * bright) + sinf(turn * 5) * 0.15f * bright;
    }
    ready = 1;
  }
  return &sample;
}

static const ROUTE_SAMPLE *sampleOf(const ROUTER *r, int track) {
  const ROUTE_SOUND *sound = r->now.sound + track;
  return sound->custom == 1 && sound->sample ? sound->sample : plainSample();
}

/* Des sons variés, comme en FM : une voie sans réglage a son propre instrument */
int ROUTE_default_program(int channel) {
  static const uint8_t program[24] = {1, 12, 25, 34, 49, 57, 74, 66, 20, 47, 5, 41, 53, 62, 14, 73, 89, 105, 81, 27, 69, 109, 115, 99};
  return program[channel % 24];
}

static int programOf(const ROUTER *r, int track) {
  const ROUTE_SOUND *sound = r->now.sound + track;
  if (!r->hasRom)
    return 0;
  if (sound->custom == 2 && r->target[track].program_like)
    return r->target[track].program_like;
  if (sound->custom != 1)
    return ROUTE_default_program(track - ROUTE_WAVE);
  return sound->program ? sound->program : sound->sample ? 0 : 1;
}

static void waveWrite(OPL4 *opl4, int reg, int value) {
  OPL4_writeIO(opl4, 0x7E, reg);
  OPL4_writeIO(opl4, 0x7F, value & 0xff);
}

static int zoneOf(int program, float note) {
  const int first = kFirstZone[program - 1], last = kFirstZone[program] - 1;
  int z = first;
  while (z < last && note > kZones[z].high + 0.5f)
    z++;
  return z;
}

/* Un instrument de la ROM, sur la puce de rechange : son sample, son enveloppe et son accord dépendent de la note */
static void playProgram(ROUTER *r, int ch, int program, const SOURCE *s, TARGET *t) {
  OPL4 *opl4 = r->opl4;
  const float note = 69.0f + 12.0f * log2f(s->hz / 440.0f);
  const int fresh = !t->key || t->attack != s->attack || t->program != program;
  const YRW_ZONE *zone;
  float ratio;
  int octave, fnum, i;

  if (fresh) {
    t->program = program;
    t->zone = zoneOf(program, note); /* une note glissée garde le sample du départ */
  }
  zone = kZones + t->zone;
  ratio = exp2f(((note - 60.0f) * zone->scaling * 1.28f + (60 << 7) + zone->pitch) / 1536.0f - 8.0f);
  octave = (int)floorf(log2f(ratio));
  octave = octave < -8 ? -8 : octave > 7 ? 7 : octave;
  fnum = (int)lroundf((ratio / exp2f((float)octave) - 1.0f) * 1024.0f);
  fnum = fnum < 0 ? 0 : fnum > 1023 ? 1023 : fnum;

  if (fresh) {
    waveWrite(opl4, 0x68 + ch, 0);
    OPL4_calc(opl4); /* la puce ne voit une note relâchée qu'à l'échantillon suivant */
    waveWrite(opl4, 0x02, 0x10); /* mode OPL4, sans accès à la mémoire */
    waveWrite(opl4, 0x20 + ch, fnum << 1 | zone->tone >> 8);
    waveWrite(opl4, 0x08 + ch, zone->tone); /* charge aussi les réglages du sample, remplacés ensuite */
    waveWrite(opl4, 0x38 + ch, (octave & 15) << 4 | fnum >> 7);
    waveWrite(opl4, 0x50 + ch, zone->level << 1 | 1);
    for (i = 0; i < 5; i++)
      waveWrite(opl4, 0x80 + i * 0x18 + ch, zone->reg[i]);
    waveWrite(opl4, 0x68 + ch, 0x80);
    return;
  }
  i = ((octave & 15) << 4 | fnum >> 7) & 0xff;
  if (opl4->wave_reg[0x38 + ch] != i)
    waveWrite(opl4, 0x38 + ch, i);
  i = (fnum << 1 | zone->tone >> 8) & 0xff;
  if (opl4->wave_reg[0x20 + ch] != i)
    waveWrite(opl4, 0x20 + ch, i);
}

static float calcWave(ROUTER *r, int track) {
  TARGET *t = r->target + track;
  const ROUTE_SAMPLE *sample = sampleOf(r, track);
  const float *x = sample->data;
  const uint32_t length = sample->length;
  uint32_t i, next;
  float value;
  if (t->pos >= length) {
    if (sample->loop + 1 >= length) {
      t->last = 0.0f;
      return t->tail *= 0.96f;
    }
    t->pos = sample->loop + fmod(t->pos - length, length - sample->loop);
  }
  i = (uint32_t)t->pos;
  next = i + 1 < length ? i + 1 : sample->loop + 1 < length ? sample->loop : i;
  value = x[i] + (x[next] - x[i]) * (float)(t->pos - i);
  t->pos += t->step;
  t->last = value;
  t->tail *= 0.96f;
  return value + t->tail;
}

static void event(ROUTER *r, int slot, int kind, int note, int value) {
  ROUTE_EVENT *e = r->events + r->eventCount;
  if (r->eventCount >= MOST_EVENTS) /* personne ne les ramasse : un export */
    return;
  e->at = r->clock;
  e->slot = (uint8_t)slot;
  e->kind = (uint8_t)kind;
  e->note = (uint8_t)note;
  e->value = (uint16_t)value;
  r->eventCount++;
}

/* Une note MIDI : un numéro, une vélocité, et le reste en hauteur et en volume */
static void playMidi(ROUTER *r, const VM *vm, int slot, const ROUTE_SOUND *sound, const SOURCE *s, TARGET *t) {
  const float pitch = 69.0f + 12.0f * log2f(s->hz / 440.0f);
  const float level = s->gain > 1.0f ? 1.0f : s->gain;
  const int loud = (int)lroundf(127.0f * sqrtf(level)); /* la courbe habituelle des synthétiseurs */
  int bend, expression;

  /* Une attaque en douceur part trop bas : on retient jusqu'où elle est montée, pour frapper juste la prochaine fois */
  if (t->struck && t->key && t->attack == s->attack && loud > t->peak)
    t->peak = loud > 127 ? 127 : loud;
  if (t->struck && ((r->steps - t->struck) * STEP > SWELL || t->attack != s->attack)) {
    if ((r->steps - t->struck) * STEP > 1500) /* une note trop courte n'apprend rien */
      t->swell[t->first] = (uint8_t)t->peak;
    t->struck = 0;
  }

  /* Un glissé sort de la portée de la molette : c'est une autre note */
  if (!t->key || t->attack != s->attack || fabsf(pitch - t->note) > (sound->bend ? 1.95f : 0.65f)) {
    int note = (int)lroundf(pitch);
    if (t->key)
      event(r, slot, ROUTE_NOTE_OFF, t->note, 0);
    note = note < 0 ? 0 : note > 127 ? 127 : note;
    bend = sound->bend ? 8192 + (int)lroundf((pitch - note) * 4096.0f) : 8192;
    bend = bend < 0 ? 0 : bend > 16383 ? 16383 : bend;
    expression = sound->follow ? loud : 127;
    /* Le morceau a changé d'instrument : l'appareil aussi, juste avant la note */
    if (sound->custom == 2) {
      int nearest;
      if (ROUTE_read_instrument(vm, r->from[ROUTE_MIDI + slot], NULL, &nearest) >= 0) {
        const ROUTE_MIDI_SOUND *like = &r->now.midi[slot][nearest & 15];
        const int wanted = like->program | (like->bank + 1) << 8;
        if (like->program && wanted != t->sound) {
          event(r, slot, ROUTE_PROGRAM, like->program, like->bank + 1);
          t->sound = wanted;
        }
      }
    }
    if (bend != t->bend)
      event(r, slot, ROUTE_BEND, 0, bend);
    if (expression != t->expression)
      event(r, slot, ROUTE_EXPRESSION, 0, expression);
    t->first = t->peak = loud < 1 ? 1 : loud > 127 ? 127 : loud;
    t->struck = r->steps ? r->steps : 1;
    event(r, slot, ROUTE_NOTE_ON, note, sound->follow ? 100 : t->swell[t->first] ? t->swell[t->first] : t->first);
    t->note = note;
    t->bend = bend;
    t->expression = expression;
    t->sent = r->steps;
    return;
  }
  if (r->steps - t->sent < 8)
    return;
  bend = sound->bend ? 8192 + (int)lroundf((pitch - t->note) * 4096.0f) : 8192;
  bend = bend < 0 ? 0 : bend > 16383 ? 16383 : bend;
  if (abs(bend - t->bend) > 40) { /* un centième de demi-ton */
    event(r, slot, ROUTE_BEND, 0, bend);
    t->bend = bend;
    t->sent = r->steps;
  }
  expression = sound->follow ? loud : 127;
  if (expression != t->expression) {
    event(r, slot, ROUTE_EXPRESSION, 0, expression);
    t->expression = expression;
    t->sent = r->steps;
  }
}

static void releaseDrum(ROUTER *r, int track, int drum) {
  RHYTHM *b = drumsTo(r, track);
  if (track >= ROUTE_MIDI)
    event(r, track - ROUTE_MIDI, ROUTE_NOTE_OFF, b->note[drum], 0);
  else if (b->voice[drum] >= 0)
    waveWrite(r->opl4, 0x68 + b->voice[drum], 0);
  b->left[drum] = 0;
}

static void release(ROUTER *r, int track) {
  const int d = deviceOf(track), ch = track - kFirst[d];
  TARGET *t = r->target + track;
  if (isDrums(r->from[track]) && (d == MIDI_ || (d == WAVE_ && t->program))) {
    int i;
    for (i = 0; i < ROUTE_DRUMS; i++)
      if (d == WAVE_ || drumsTo(r, track)->left[i])
        releaseDrum(r, track, i);
    t->key = 0;
    return;
  }
  if (d == OPLL_) {
    opllWrite(r->opll, 0x20 + ch, r->opll->reg[0x20 + ch] & ~0x10);
  } else if (d == OPL_) {
    FMCHIP chip = {r->opl, NULL, r->opl->reg};
    fmWrite(&chip, 0xB0 + ch, r->opl->reg[0xB0 + ch] & ~0x20);
  } else if (d == MOON_) {
    FMCHIP chip = {NULL, r->opl4, r->moonReg};
    const int reg = (ch < 9 ? 0xB0 : 0x1B0) + ch % 9;
    fmWrite(&chip, reg, r->moonReg[reg] & ~0x20);
  } else if (d == MIDI_) {
    event(r, ch, ROUTE_NOTE_OFF, t->note, 0);
  } else if (d == WAVE_ && t->program) {
    waveWrite(r->opl4, 0x68 + ch, 0);
  } else {
    t->want = 0.0f;
  }
  t->key = 0;
}

/* L'OPLL ne relâche pas une note comme l'OPL. Un son qui décroît tout seul (sans SUS) s'arrête vite, à la vitesse 7 et non à
   celle de RR ; avec le « sustain » de la voie, à la vitesse 5. Sinon, les basses, guitares et pianos traînent. Et son
   modulateur ne se relâche jamais. */
static void releaseLikeOpll(ROUTER *r, const VM *vm, int track, const ROUTE_SOUND *sound) {
  const int from = r->from[track], d = deviceOf(track), voice = track - kFirst[d];
  const int reg = 0x80 + kOperator[voice % 9] + (voice < 9 ? 0 : 0x100);
  FMCHIP chip = {d == OPL_ ? r->opl : NULL, r->opl4, d == OPL_ ? r->opl->reg : r->moonReg};
  int i;
  if ((d != OPL_ && d != MOON_) || !sound->custom || from < ROUTE_OPLL || from >= ROUTE_OPL)
    return;
  for (i = 0; i < 2; i++) {
    const ROUTE_OPERATOR *o = sound->op + i;
    int rate = o->rr & 15;
    if (i || sound->additive)
      rate = vm->opll->reg[0x20 + from - ROUTE_OPLL] & 0x20 ? 5 : o->sus ? rate : 7;
    else
      rate = 0;
    fmWrite(&chip, reg + i * 3, (o->sl & 15) << 4 | rate); /* la prochaine attaque remet le vrai */
  }
}

static void play(ROUTER *r, const VM *vm, int track, const SOURCE *source) {
  const int d = deviceOf(track), ch = track - kFirst[d];
  const ROUTE_SOUND *sound = r->now.sound + track;
  TARGET *t = r->target + track;
  SOURCE tuned = *source;
  const SOURCE *s = &tuned;
  if (sound->octave || sound->cents)
    tuned.hz *= exp2f(sound->octave + sound->cents / 1200.0f);
  /* Suivre l'instrument de la piste de départ. Une note déjà partie garde son sample : il ne changerait pas sans coupure */
  if (sound->custom == 2 && d != MIDI_) {
    int nearest;
    if (ROUTE_read_instrument(vm, r->from[track], &t->live, &nearest) >= 0) {
      t->live.custom = 1;
      if (!t->key || t->attack != s->attack)
        t->program_like = ROUTE_program_like(nearest);
    }
    t->live.octave = t->live.cents = 0;
    sound = &t->live; /* custom y reste à 0 tant qu'on ne sait rien : le son du morceau */
  }
  if (!s->on) {
    if (t->key) {
      releaseLikeOpll(r, vm, track, sound);
      release(r, track); /* en FM, le son s'éteint avec sa propre enveloppe */
    }
    return;
  }
  switch (d) {
  case PSG_:
    playPsg(r->psg, ch, s);
    break;
  case SCC_:
    playScc(r->scc, vm->scc, ch, sound, s);
    break;
  case OPLL_:
    playOpll(r->opll, vm->opll, ch, sound, s, t);
    break;
  case OPL_: {
    FMCHIP chip = {r->opl, NULL, r->opl->reg};
    playOpl(&chip, vm->opl->reg, 0, ch, 0, !(vm->opl->rhythm_mode && ch >= 6), ch + 1, FM_RATE,
            r->now.sound[track].custom == 1 || deviceOf(r->from[track]) != OPL_, sound, s, t);
    break;
  }
  case MOON_: {
    FMCHIP chip = {NULL, r->opl4, r->moonReg};
    const uint8_t *real = vm->opl4->fm_reg;
    const int c = ch % 9;
    /* Un son à 4 opérateurs occupe deux voies : il faut que l'autre soit libre */
    const int four = c < 3 && isFourOp(real, ch) && r->from[track + 3] < 0 && !sound->custom;
    const int bit = 1 << (c % 3 + (ch < 9 ? 0 : 3));
    const int drums = ch >= 6 && ch < 9 && real[0xBD] & 0x20;
    fmWrite(&chip, 0x105, 3); /* mode OPL4 */
    if (c < 6)
      fmWrite(&chip, 0x104, four ? r->moonReg[0x104] | bit : r->moonReg[0x104] & ~bit);
    if (vm->opl4->active && r->opl4->wave_reg[0xF8] != vm->opl4->wave_reg[0xF8]) { /* niveau général de la FM */
      OPL4_writeIO(r->opl4, 0x7E, 0xF8);
      OPL4_writeIO(r->opl4, 0x7F, vm->opl4->wave_reg[0xF8]);
    }
    playOpl(&chip, real, ch < 9 ? 0 : 0x100, c, four, vm->opl4->active && !drums, ch % 15 + 1, MOON_RATE,
            r->now.sound[track].custom == 1 || deviceOf(r->from[track]) != MOON_, sound, s, t);
    break;
  }
  case MIDI_:
    playMidi(r, vm, ch, sound, s, t);
    break;
  case WAVE_: {
    const ROUTE_SAMPLE *sample = sampleOf(r, track);
    const int program = programOf(r, track);
    if (program) {
      fmWrite(&(FMCHIP){NULL, r->opl4, r->moonReg}, 0x105, 3); /* mode OPL4 */
      playProgram(r, ch, program, s, t);
      break;
    }
    t->program = 0;
    if (!t->key || t->attack != s->attack) {
      t->tail = t->last * t->gain;
      t->tail = t->want > 0.05f ? t->tail / t->want : 0.0f;
      t->pos = 0.0;
    }
    t->step = (double)s->hz / sample->hz * sample->rate / r->rate;
    break;
  }
  }
  t->want = s->gain > 1.0f ? 1.0f : s->gain;
  if (!t->key && d >= OPLL_)
    t->gain = t->want; /* l'attaque est celle de l'instrument */
  t->key = 1;
  t->attack = s->attack;
}

/* ------------------------------------------------------------------------------------------------------------------
 * La rythmique de l'OPLL
 * --------------------------------------------------------------------------------------------------------------- */
#define DRUM_STEPS(ms) ((int)((ms) * 44.1f / STEP) + 1)

/* Ses percussions dans la batterie de la ROM d'ondes : regions_drums de yrw801.c, touches 42, 49, 45, 38 et 36 */
static const YRW_ZONE kKit[ROUTE_DRUMS] = {
  {42, 42, 0x079, 6160, 100, 7, {0x00, 0xf5, 0x19, 0x09, 0x00}},
  {49, 49, 0x031, 4395, 100, 2, {0x00, 0xf0, 0x05, 0x05, 0x00}},
  {45, 45, 0x0c8, 5394, 100, 12, {0x00, 0xf6, 0x16, 0x06, 0x00}},
  {38, 38, 0x0d1, 4298, 100, 12, {0x00, 0xf0, 0x05, 0x05, 0x00}},
  {36, 36, 0x011, 4370, 100, 2, {0x00, 0xf0, 0x00, 0x06, 0x00}},
};
/* Les mêmes en General MIDI : charleston fermée, cymbale, tom grave, caisse claire, grosse caisse */
static const uint8_t kDrumNote[ROUTE_DRUMS] = {42, 49, 45, 38, 36};
/* Avec un instrument à la place de la batterie : une note par percussion */
static const uint8_t kToneNote[ROUTE_DRUMS] = {76, 69, 45, 55, 36};

/* Sur une piste qui n'a qu'une voie : une note qui tombe et s'éteint vite, ou du bruit quand la puce en a */
static const struct {
  float from, to, fall; /* Hz, et la durée de la chute, en ms */
  float decay;          /* ms */
  uint8_t noise;        /* 1 : du bruit seul, 2 : avec la note */
  uint8_t period;       /* celle du bruit du PSG */
} kBeat[ROUTE_DRUMS] = {
  {1760.0f, 1760.0f, 1.0f, 18.0f, 1, 1},
  {880.0f, 880.0f, 1.0f, 110.0f, 1, 5},
  {190.0f, 105.0f, 45.0f, 75.0f, 0, 0},
  {260.0f, 180.0f, 20.0f, 50.0f, 2, 9},
  {170.0f, 52.0f, 22.0f, 65.0f, 0, 0},
};

static void strikeWave(ROUTER *r, const RHYTHM *b, int drum, const YRW_ZONE *zone, float note) {
  OPL4 *opl4 = r->opl4;
  const int ch = b->voice[drum];
  const float ratio = exp2f(((note - 60.0f) * zone->scaling * 1.28f + (60 << 7) + zone->pitch) / 1536.0f - 8.0f);
  int octave = (int)floorf(log2f(ratio)), fnum, i;
  octave = octave < -8 ? -8 : octave > 7 ? 7 : octave;
  fnum = (int)lroundf((ratio / exp2f((float)octave) - 1.0f) * 1024.0f);
  fnum = fnum < 0 ? 0 : fnum > 1023 ? 1023 : fnum;
  waveWrite(opl4, 0x20 + ch, fnum << 1 | zone->tone >> 8);
  waveWrite(opl4, 0x08 + ch, zone->tone);
  waveWrite(opl4, 0x38 + ch, (octave & 15) << 4 | fnum >> 7);
  waveWrite(opl4, 0x50 + ch, zone->level << 1 | 1);
  for (i = 0; i < 5; i++)
    waveWrite(opl4, 0x80 + i * 0x18 + ch, zone->reg[i]);
  waveWrite(opl4, 0x68 + ch, 0x80);
}

static void psgMode(PSG *psg, int ch, int tone, int noise) {
  PSG_writeReg(psg, 7, (psg->reg[7] & ~(9 << ch) & 0x3f) | (tone ? 0 : 1 << ch) | (noise ? 0 : 8 << ch));
}

/* ------------------------------------------------------------------------------------------------------------------
 * Le bruit du PSG : reconnaître les percussions
 *
 * Un coup, c'est un bruit qui monte d'un seul élan. On le juge à sa couleur (registre 6 : de clair à sombre), à la note
 * qui l'accompagne et à sa durée. La durée ne se sait qu'après : on la retient pour le coup suivant de la même sorte.
 * --------------------------------------------------------------------------------------------------------------- */
enum { HH = 0, CYM, TOM, SD, BD };
#define SETTLE 5 /* lectures : le temps que le morceau ait écrit tous ses registres, 3,6 ms */

/* Le PSG joue ses charlestons bien plus bas que ses grosses caisses : on resserre l'écart, et l'ensemble passe derrière la
   musique. HH, CYM, TOM, SD, BD : -2, -3, -4,5, -4 et -5 dB */
static const float kNoiseMix[ROUTE_DRUMS] = {0.79f, 0.71f, 0.60f, 0.63f, 0.56f};

static int drumLike(NOISE *n, const NOISE_KIND *kind, int period, float hz) {
  const float ms = kind->length ? kind->length * STEP / 44.1f : 60.0f;
  if (hz > 0.0f && kind->fall >= 4) { /* une note qui tombe avec le bruit : une peau */
    const float end = hz * exp2f(-kind->fall / 12.0f);
    if (end < 100.0f)
      return BD;
    if (end < 260.0f && period >= 14)
      return TOM;
    n->middle++;
    return SD;
  }
  if (ms > 125.0f)
    return CYM;
  if (period <= 4)
    return HH;
  if (period < 20) {
    if (period < 9 && ms < 25.0f)
      return HH;
    n->middle++;
    return SD;
  }
  /* Sombre : la grosse caisse. Mais si le morceau n'a rien de plus clair pour la caisse claire, c'est elle */
  n->dark++;
  return n->middle || n->dark <= 4 ? BD : SD;
}

static void hearNoise(NOISE *n, const PSG *psg) {
  const int period = psg->reg[6] & 31 ? psg->reg[6] & 31 : 1;
  int ch, i;
  for (i = 0; i < ROUTE_DRUMS; i++)
    n->glow[i] *= 0.985f; /* le voyant de la fenêtre */
  for (ch = 0; ch < 3; ch++) {
    NOISE_VOICE *v = n->voice + ch;
    float hz, level = noiseLevel(psg, ch, &hz);
    const int quiet = level < 0.01f, recolored = period != v->period && v->still * STEP > 2600;
    v->still = period == v->period ? v->still + (v->still < 10000) : 0;
    v->period = period;
    v->age += v->age < 60000;

    if (v->waiting) {
      if (level > v->peak)
        v->peak = level;
      if (--v->waiting)
        continue;
      if (quiet) /* un registre écrit avant l'autre : ce n'était rien */
        v->low = 0.0f;
      else {
        int drum;
        v->kind = ch << 6 | (hz > 0.0f) << 5 | period;
        v->hz = v->deep = hz;
        v->low = level;
        drum = drumLike(n, n->kind + v->kind, period, hz);
        n->keys[drum]++;
        n->gain[drum] = kNoiseMix[drum] * powf(v->peak, 0.85f);
        n->glow[drum] = v->peak;
      }
      continue;
    }

    /* Ce qu'on apprend du coup en cours */
    if (v->kind >= 0) {
      NOISE_KIND *kind = n->kind + v->kind;
      if (hz > 0.0f && v->age * STEP < 4400 && hz < v->deep) {
        v->deep = hz;
        i = (int)(12.0f * log2f(v->hz / hz));
        if (i > kind->fall)
          kind->fall = (uint8_t)(i > 60 ? 60 : i);
      }
      if (!v->measured && level < v->peak * 0.25f) {
        kind->length = (uint16_t)v->age;
        v->measured = 1;
      } else if (!v->measured && v->age > kind->length && v->age * STEP > 7100) /* il tient : inutile d'attendre sa fin */
        kind->length = (uint16_t)v->age;
      if (quiet)
        v->kind = -1;
    }

    /* Un nouveau coup : il sort du silence, il remonte d'un coup, ou il change de couleur après s'être tenu */
    if (!quiet && level > 0.03f && ((v->low < 0.01f) || (level > v->low * 1.9f && v->age * STEP > 2000) || (recolored && v->age * STEP > 2600))) {
      if (v->kind >= 0 && !v->measured && v->age > n->kind[v->kind].length)
        n->kind[v->kind].length = (uint16_t)v->age;
      v->kind = -1;
      v->measured = 0;
      v->waiting = SETTLE;
      v->peak = level;
      v->age = 0;
      continue;
    }
    if (quiet)
      v->low = 0.0f;
    else if (level < v->low || v->age * STEP < 2600) /* une attaque lente reste le même coup */
      v->low = level;
  }
}

void ROUTER_noise_levels(const ROUTER *r, float level[ROUTE_DRUMS]) { memcpy(level, r->noise.glow, sizeof(r->noise.glow)); }

static void playRhythm(ROUTER *r, const VM *vm, int track) {
  RHYTHM *b = drumsTo(r, track);
  const int noise = r->from[track] == ROUTE_NOISE;
  const uint8_t *keys = noise ? r->noise.keys : vm->drum_keys;
  const int d = deviceOf(track), ch = track - kFirst[d];
  const ROUTE_SOUND *sound = r->now.sound + track;
  const uint8_t *reg = vm->opll->reg;
  const uint8_t volume[ROUTE_DRUMS] = {(uint8_t)(reg[0x37] >> 4), (uint8_t)(reg[0x38] & 15), (uint8_t)(reg[0x38] >> 4),
                                       (uint8_t)(reg[0x37] & 15), (uint8_t)(reg[0x36] & 15)};
  TARGET *t = r->target + track;
  int hits = 0, i;
  for (i = 0; i < ROUTE_DRUMS; i++) {
    if (b->ready && b->seen[i] != keys[i]) {
      hits |= 1 << i;
      b->gain[i] = noise ? r->noise.gain[i] : fromDb(-3.0f * volume[i]);
    }
    b->seen[i] = keys[i];
  }
  b->ready = 1;

  if (d == MIDI_) {
    for (i = 0; i < ROUTE_DRUMS; i++) {
      if (b->left[i] && (hits >> i & 1 || --b->left[i] == 0))
        releaseDrum(r, track, i);
      if (!(hits >> i & 1))
        continue;
      if (t->bend != 8192)
        event(r, ch, ROUTE_BEND, 0, t->bend = 8192);
      if (t->expression != 127)
        event(r, ch, ROUTE_EXPRESSION, 0, t->expression = 127);
      event(r, ch, ROUTE_NOTE_ON, b->note[i] = kDrumNote[i], (int)lroundf(127.0f * sqrtf(b->gain[i])));
      b->left[i] = DRUM_STEPS(120.0f);
      t->key = 1;
    }
    return;
  }

  if (d == WAVE_ && programOf(r, track)) {
    const int program = sound->custom == 1 ? programOf(r, track) : 0; /* 0 : la batterie */
    for (i = 0; i < ROUTE_DRUMS; i++)
      if (hits >> i & 1)
        waveWrite(r->opl4, 0x68 + b->voice[i], 0);
      else if (b->left[i] && --b->left[i] == 0)
        releaseDrum(r, track, i);
    if (!hits)
      return;
    fmWrite(&(FMCHIP){NULL, r->opl4, r->moonReg}, 0x105, 3); /* mode OPL4 */
    waveWrite(r->opl4, 0x02, 0x10);
    OPL4_calc(r->opl4); /* la puce ne voit une note relâchée qu'à l'échantillon suivant */
    for (i = 0; i < ROUTE_DRUMS; i++) {
      const float note = kToneNote[i] + sound->octave * 12 + sound->cents / 100.0f;
      if (!(hits >> i & 1))
        continue;
      if (program)
        strikeWave(r, b, i, kZones + zoneOf(program, note), note);
      else
        strikeWave(r, b, i, kKit + i, 60.0f);
      b->left[i] = program ? DRUM_STEPS(150.0f) : DRUM_STEPS(2500.0f); /* une percussion s'éteint toute seule */
    }
    t->program = 1;
    t->key = 1;
    return;
  }

  /* Une seule voix : la grosse caisse et la caisse claire passent avant le reste */
  {
    const int sampled = d == WAVE_ && sound->custom == 1 && sound->sample, fm = d >= OPLL_ && d <= MOON_;
    float ms;
    t->program = 0;
    b->age++;
    for (i = ROUTE_DRUMS - 1; i >= 0 && !(hits >> i & 1); i--)
      ;
    if (i >= 0 && (i >= b->playing || b->age > DRUM_STEPS(70.0f) || !b->hit.on)) {
      b->playing = i;
      b->age = 0;
      b->hit.attack++;
      b->hit.on = 1;
    }
    i = b->playing;
    ms = b->age * STEP / 44.1f;
    if (sampled) {
      static const int8_t up[ROUTE_DRUMS] = {12, 9, 5, 7, 0};
      b->hit.hz = sampleOf(r, track)->hz * exp2f(up[i] / 12.0f);
      b->hit.gain = b->gain[i];
      b->hit.on = b->hit.on && ms < 3000.0f;
    } else if (fm) { /* l'instrument a sa propre enveloppe */
      b->hit.hz = i == 0 ? 1760.0f : i == 1 ? 880.0f : i == 2 ? 110.0f : i == 3 ? 196.0f : 65.4f;
      b->hit.gain = b->gain[i];
      b->hit.on = b->hit.on && ms < 60.0f;
    } else {
      b->hit.hz = kBeat[i].to + (kBeat[i].from - kBeat[i].to) * expf(-ms / kBeat[i].fall);
      b->hit.gain = b->gain[i] * expf(-ms / kBeat[i].decay);
      b->hit.on = b->hit.on && ms < kBeat[i].decay * 6;
    }
    if (!b->hit.on && !t->key)
      return;
    if (d == PSG_ && b->age == 0) {
      psgMode(r->psg, ch, kBeat[i].noise != 1, kBeat[i].noise);
      if (kBeat[i].noise)
        PSG_writeReg(r->psg, 6, kBeat[i].period);
    }
    play(r, vm, track, &b->hit);
    if (d == SCC_ && !sound->custom && kBeat[i].noise) /* une onde au hasard, sans cesse renouvelée : du bruit */
      for (i = 0; i < 32; i++) {
        b->noise = b->noise * 1103515245u + 12345u;
        r->scc->wave[ch][i] = (int8_t)(b->noise >> 24);
      }
  }
}

/* ------------------------------------------------------------------------------------------------------------------ */

static void prepare(ROUTER *r);

ROUTER *ROUTER_new(uint32_t rate) {
  ROUTER *r = calloc(1, sizeof(ROUTER));
  if (!r)
    return NULL;
  r->rate = rate;
  r->glide = 1.0f - expf(-1.0f / (0.0012f * rate));
  memset(r->now.to, -1, sizeof(r->now.to));
  plainSample();
  memset(r->from, -1, sizeof(r->from));
  prepare(r);
  return r;
}

void ROUTER_delete(ROUTER *r) {
  if (!r)
    return;
  if (r->psg)
    PSG_delete(r->psg);
  if (r->scc)
    SCC_delete(r->scc);
  if (r->opll)
    OPLL_delete(r->opll);
  RATE_delete(r->opllRate);
  RATE_delete(r->oplRate);
  if (r->opl)
    OPL_delete(r->opl);
  if (r->opl4)
    OPL4_delete(r->opl4);
  free(r->pending);
  free(r);
}

/* Les voies restent les mêmes : elles ne dépendent que des câbles */
static void resetRhythm(RHYTHM *b) {
  b->ready = b->playing = b->age = 0;
  memset(b->left, 0, sizeof(b->left));
  memset(b->gain, 0, sizeof(b->gain));
  memset(&b->hit, 0, sizeof(b->hit));
}

static void prepare(ROUTER *r) {
  int i;
  for (i = ROUTE_MIDI; i < ROUTE_RHYTHM; i++)
    if (r->target[i].key)
      release(r, i);
  if (r->psg) {
    PSG_reset(r->psg);
    PSG_setVolumeMode(r->psg, 1);
    PSG_writeReg(r->psg, 7, 0x38);
    for (i = 0; i < 3; i++)
      PSG_writeReg(r->psg, 8 + i, 15);
  }
  if (r->scc) {
    SCC_reset(r->scc);
    SCC_writeReg(r->scc, 0xE0, 1); /* SCC+ : une onde à elle pour la voie 5 */
    SCC_writeReg(r->scc, 0xE1, 0x1f);
    for (i = 0; i < 5; i++)
      SCC_writeReg(r->scc, 0xD0 + i, 15);
  }
  if (r->opll) {
    OPLL_reset(r->opll);
    RATE_reset(r->opllRate);
    OPLL_reset_patch(r->opll, OPLL_2413_TONE);
  }
  if (r->opl) {
    OPL_reset(r->opl);
    RATE_reset(r->oplRate);
    for (i = 0x20; i < 0xD0; i++) /* les timbres survivent au reset */
      OPL_writeReg(r->opl, i, 0);
  }
  if (r->opl4)
    OPL4_reset(r->opl4);
  memset(r->moonReg, 0, sizeof(r->moonReg));
  memset(r->moon, 0, sizeof(r->moon));
  memset(r->source, 0, sizeof(r->source));
  memset(r->target, 0, sizeof(r->target));
  resetRhythm(r->rhythm);
  resetRhythm(r->rhythm + 1);
  memset(&r->noise, 0, sizeof(r->noise));
  for (i = 0; i < 3; i++)
    r->noise.voice[i].kind = -1;
  for (i = ROUTE_MIDI; i < ROUTE_RHYTHM; i++)
    r->target[i].bend = r->target[i].expression = -1; /* à envoyer avec la première note */
  r->count = 0;
}

void ROUTER_reset(ROUTER *r) { prepare(r); }

void ROUTER_use_rom(ROUTER *r, OPL4 *real) { r->rom = OPL4_has_rom(real) ? real : NULL; }

void ROUTER_set(ROUTER *r, const ROUTES *routes) {
  ROUTES *fresh = calloc(1, sizeof(ROUTES));
  uint8_t taken[ROUTE_TRACKS] = {0}, need[DEVICES] = {0};
  int i;
  int8_t *clean;
  if (!fresh)
    return;
  if (routes)
    *fresh = *routes;
  clean = fresh->to;
  for (i = 0; i < ROUTE_TRACKS; i++) {
    const int t = routes ? clean[i] : -1;
    clean[i] = -1;
    if (t < 0 || t >= ROUTE_RHYTHM || t == i || taken[t] || (i >= ROUTE_MIDI && i < ROUTE_RHYTHM))
      continue;
    taken[t] = 1;
    need[deviceOf(t)] = 1;
    clean[i] = (int8_t)t;
  }
  /* Les puces d'abord : le son peut s'en servir dès que la version change */
  if (need[PSG_] && !r->psg) {
    PSG *psg = PSG_new((uint32_t)CLOCK, r->rate);
    PSG_setClockDivider(psg, 1);
    PSG_set_quality(psg, 1);
    PSG_reset(psg);
    PSG_setVolumeMode(psg, 1);
    PSG_writeReg(psg, 7, 0x38);
    for (i = 0; i < 3; i++)
      PSG_writeReg(psg, 8 + i, 15);
    r->psg = psg;
  }
  if (need[SCC_] && !r->scc) {
    SCC *scc = SCC_new((uint32_t)CLOCK, r->rate);
    SCC_set_quality(scc, 1);
    SCC_reset(scc);
    SCC_writeReg(scc, 0xE0, 1);
    SCC_writeReg(scc, 0xE1, 0x1f);
    for (i = 0; i < 5; i++)
      SCC_writeReg(scc, 0xD0 + i, 15);
    r->scc = scc;
  }
  if (need[OPLL_] && !r->opll) {
    OPLL *opll = OPLL_new((uint32_t)CLOCK, FM_NATIVE((uint32_t)CLOCK));
    r->opllRate = RATE_new(CLOCK / 72, r->rate, 14);
    OPLL_reset(opll);
    OPLL_reset_patch(opll, OPLL_2413_TONE);
    r->opll = opll;
  }
  if (need[OPL_] && !r->opl) {
    r->oplRate = RATE_new(CLOCK / 72, r->rate, 15);
    r->opl = OPL_new((uint32_t)CLOCK, FM_NATIVE((uint32_t)CLOCK));
  }
  if ((need[MOON_] || (need[WAVE_] && r->rom)) && !r->opl4) {
    OPL4 *opl4 = OPL4_new(r->rate);
    if (opl4) {
      opl4->wave_mask = 0xffffff;
      opl4->fm_mask = 0x3ffff;
      r->hasRom = r->rom && OPL4_copy_rom(opl4, r->rom) == 0;
      __atomic_store_n(&r->opl4, opl4, __ATOMIC_RELEASE);
    } else
      for (i = 0; i < ROUTE_TRACKS; i++)
        if (clean[i] >= ROUTE_MOON && clean[i] < ROUTE_WAVE)
          clean[i] = -1;
  }
  free(__atomic_exchange_n(&r->pending, fresh, __ATOMIC_ACQ_REL)); /* celui d'avant, si le son ne l'a pas encore pris */
}

/* Les nouveaux branchements, pris entre deux échantillons */
static void rewire(ROUTER *r, const ROUTES *fresh) {
  int8_t from[ROUTE_TRACKS];
  int before[ROUTE_MIDI - ROUTE_WAVE], i;
  uint32_t taken;
  memset(from, -1, sizeof(from));
  memset(r->targets, 0, sizeof(r->targets));
  memset(r->moved, 0, sizeof(r->moved));
  r->any = 0;
  for (i = 0; i < ROUTE_TRACKS; i++) {
    const int t = fresh->to[i], d = deviceOf(i);
    if (r->now.to[i] != t)
      memset(r->source + i, 0, sizeof(SOURCE));
    if (t < 0)
      continue;
    from[t] = (int8_t)i;
    r->any = 1;
    r->moved[d] |= 1u << (i - kFirst[d]);
    r->targets[deviceOf(t)] |= 1u << (t - kFirst[deviceOf(t)]);
  }
  for (i = 0; i < ROUTE_TRACKS; i++) {
    if (from[i] == r->from[i])
      continue;
    if (r->target[i].key)
      release(r, i);
    if (r->from[i] == ROUTE_RHYTHM || from[i] == ROUTE_RHYTHM)
      resetRhythm(r->rhythm);
    if (r->from[i] == ROUTE_NOISE || from[i] == ROUTE_NOISE)
      resetRhythm(r->rhythm + 1);
    if (isDrums(r->from[i]) && i < ROUTE_SCC)
      psgMode(r->psg, i, 1, 0);
    memset(r->target + i, 0, sizeof(TARGET));
    r->target[i].bend = r->target[i].expression = -1;
    r->from[i] = from[i];
  }
  for (i = ROUTE_WAVE; i < ROUTE_MIDI; i++)
    if (fresh->sound[i].custom != r->now.sound[i].custom || fresh->sound[i].sample != r->now.sound[i].sample)
      r->target[i].pos = 1e9; /* un autre sample : à partir de la prochaine note */
  for (i = ROUTE_MIDI; i < ROUTE_RHYTHM; i++)
    if (fresh->sound[i].custom != r->now.sound[i].custom)
      r->target[i].sound = 0; /* entre-temps, l'appareil a reçu un autre son */
  for (i = ROUTE_WAVE; i < ROUTE_MIDI; i++)
    before[i - ROUTE_WAVE] = programOf(r, i);
  r->now = *fresh;
  /* D'un sample à la puce, ou l'inverse : la note en cours s'arrête */
  for (i = ROUTE_WAVE; i < ROUTE_MIDI; i++)
    if (before[i - ROUTE_WAVE] != programOf(r, i) && r->target[i].key) {
      release(r, i);
      if (!r->target[i].program != !programOf(r, i))
        r->target[i].gain = r->target[i].want = 0.0f;
    }
  if (r->opl4)
    r->opl4->fm_mask = ~r->targets[MOON_];
  r->chipWaves = 0;
  for (i = 0; i < 24; i++)
    if (r->targets[WAVE_] >> i & 1 && programOf(r, ROUTE_WAVE + i))
      r->chipWaves |= 1u << i;
  /* Une batterie joue à cinq voix : la voie branchée, et quatre que personne n'utilise */
  taken = r->targets[WAVE_];
  for (i = 0; i < 2; i++) {
    RHYTHM *b = r->rhythm + i;
    const int track = r->now.to[ROUTE_RHYTHM + i];
    memset(b->voice, -1, sizeof(b->voice));
    b->voices = 0;
    if (track >= ROUTE_WAVE && track < ROUTE_MIDI && r->chipWaves >> (track - ROUTE_WAVE) & 1) {
      int drum, next = track - ROUTE_WAVE;
      for (drum = ROUTE_DRUMS - 1; drum >= 0; drum--) {
        b->voice[drum] = (int8_t)next;
        b->voices |= 1u << next;
        taken |= 1u << next;
        for (next = 23; next >= 0 && taken >> next & 1; next--)
          ;
        if (next < 0)
          next = track - ROUTE_WAVE; /* tout est pris : elles se partagent la même */
      }
    }
  }
  if (r->opl4)
    r->opl4->wave_mask = ~(r->chipWaves | r->rhythm[0].voices | r->rhythm[1].voices);
}

int ROUTER_update(ROUTER *r) {
  ROUTES *fresh;
  if (!__atomic_load_n(&r->pending, __ATOMIC_RELAXED))
    return 0;
  if (!(fresh = __atomic_exchange_n(&r->pending, NULL, __ATOMIC_ACQ_REL)))
    return 0;
  rewire(r, fresh);
  free(fresh);
  r->count = 0;
  return 1;
}

int ROUTER_take_events(ROUTER *r, ROUTE_EVENT *out, int max) {
  const int count = r->eventCount < max ? r->eventCount : max;
  memcpy(out, r->events, count * sizeof(ROUTE_EVENT));
  r->eventCount = 0;
  r->clock = 0;
  return count;
}

void ROUTER_resume_midi(ROUTER *r) { __atomic_store_n(&r->resume, 1, __ATOMIC_RELEASE); }

uint32_t ROUTER_busy(ROUTER *r, int device) { return r->moved[device] | r->targets[device]; }
uint32_t ROUTER_moved(ROUTER *r, int device) { return r->moved[device]; }

/* Ses cinq voies d'ondes, chacune à la force de son coup */
static float drumsOf(const ROUTER *r, const RHYTHM *b) {
  float sum = 0.0f;
  int i;
  for (i = 0; i < ROUTE_DRUMS; i++)
    if (b->voice[i] >= 0)
      sum += r->moon[36 + b->voice[i] * 2] * b->gain[i];
  return sum;
}

/* La profondeur du trémolo et du vibrato, commune à toute la puce : celle de l'OPLL est fixe (4,8 dB et 14 centièmes de
   demi-ton) et vaut aussi pour les sons à soi ; un son venu de l'OPL ou de l'OPL4 garde celle du morceau */
static int depthOf(const ROUTER *r, const VM *vm, int track) {
  const int from = r->from[track], custom = r->now.sound[track].custom, d = deviceOf(custom == 2 ? from : track);
  if (custom == 1)
    return 0xC0;
  return (d == OPL_ ? vm->opl->reg[0xBD] : d == MOON_ ? vm->opl4->fm_reg[0xBD] : 0xC0) & 0xC0;
}

void ROUTER_calc(ROUTER *r, VM *vm, int sega, const uint32_t mask[ROUTE_DEVICES], int16_t *out[26], int32_t moon[4]) {
  int i, d;
  r->clock++;
  if (!sega && r->noise.count-- == 0) {
    r->noise.count = STEP - 1;
    hearNoise(&r->noise, vm->psg);
  }
  if (!r->any)
    return;
  if (__atomic_exchange_n(&r->resume, 0, __ATOMIC_ACQ_REL))
    for (i = ROUTE_MIDI; i < ROUTE_RHYTHM; i++) {
      r->target[i].key = 0; /* déjà relâchée par la pause */
      r->target[i].bend = r->target[i].expression = -1;
      if (isDrums(r->from[i]))
        memset(drumsTo(r, i)->left, 0, sizeof(r->rhythm->left));
    }

  if (r->count == 0) {
    int depth[2] = {0, 0};
    r->count = STEP;
    r->steps++;
    for (i = 0; i < ROUTE_TRACKS; i++) {
      NOTE n;
      if (r->now.to[i] < 0)
        continue;
      d = deviceOf(r->now.to[i]);
      if (d == OPL_ || d == MOON_)
        depth[d == MOON_] |= depthOf(r, vm, r->now.to[i]);
      if (isDrums(i)) {
        playRhythm(r, vm, r->now.to[i]);
        continue;
      }
      readNote(vm, sega, i, &n);
      follow(r->source + i, &n, r->now.to[i] >= ROUTE_OPLL && deviceOf(r->now.to[i]) != WAVE_,
             deviceOf(r->now.to[i]) == MIDI_);
      play(r, vm, r->now.to[i], r->source + i);
    }
    if (r->targets[OPL_])
      fmWrite(&(FMCHIP){r->opl, NULL, r->opl->reg}, 0xBD, depth[0]);
    if (r->targets[MOON_])
      fmWrite(&(FMCHIP){NULL, r->opl4, r->moonReg}, 0xBD, depth[1]);
  }
  r->count--;

  if (r->targets[PSG_])
    PSG_calc(r->psg);
  if (r->targets[SCC_])
    SCC_calc(r->scc);
  if (r->targets[OPLL_])
    RATE_calc_opll(r->opllRate, r->opll, r->opllOut);
  if (r->targets[OPL_])
    RATE_calc_opl(r->oplRate, r->opl, r->oplOut);
  if (r->targets[MOON_] || r->chipWaves) {
    float voices[OPL4_VOICES * 2];
    OPL4_calc(r->opl4);
    OPL4_voices(r->opl4, voices);
    memcpy(r->moon, voices, sizeof(r->moon));
  }

  for (i = 0; i < ROUTE_TRACKS; i++) {
    TARGET *t = r->target + i;
    int ch, muted;
    if (r->from[i] < 0 && r->now.to[i] < 0)
      continue;
    d = deviceOf(i);
    ch = i - kFirst[d];
    if (d == MIDI_)
      continue; /* rien à entendre ici */
    if (d == NOISE_)
      continue; /* retiré des voies du PSG par kssplay.c */
    if (d == RHYTHM_) { /* partie ailleurs : les cinq percussions se taisent, juste après les neuf voies */
      memset(out[ROUTE_OPLL] + 9, 0, ROUTE_DRUMS * sizeof(int16_t));
      continue;
    }
    muted = mask[d] >> ch & 1;
    if (r->from[i] >= 0) {
      t->gain += (t->want - t->gain) * (d == WAVE_ && !t->key && !t->program ? r->glide / 40 : r->glide); /* un sample s'éteint en 50 ms */
      if (t->want == 0.0f && t->gain < 0.0002f)
        t->gain = 0.0f;
      if (d == WAVE_) {
        const float value = r->chipWaves >> ch & 1 ? (isDrums(r->from[i]) ? drumsOf(r, drumsTo(r, i)) : r->moon[36 + ch * 2] * t->gain) : t->gain > 0.0f || t->key ? calcWave(r, i) * t->gain * kWaveLevel : 0.0f;
        const int at = 36 + ch * 2;
        r->moon[at] = r->moon[at + 1] = muted ? 0.0f : value;
        moon[2] += (int32_t)r->moon[at];
        moon[3] += (int32_t)r->moon[at];
        continue;
      }
      if (d == MOON_) {
        const float gain = muted ? 0.0f : t->gain;
        r->moon[ch * 2] *= gain;
        r->moon[ch * 2 + 1] *= gain;
        moon[0] += (int32_t)r->moon[ch * 2];
        moon[1] += (int32_t)r->moon[ch * 2 + 1];
        continue;
      }
      {
        const int16_t raw = d == PSG_ ? r->psg->ch_out[ch] : d == SCC_ ? r->scc->ch_out[ch]
                          : d == OPLL_ ? r->opllOut[ch] : r->oplOut[ch];
        *out[i] = muted ? 0 : (int16_t)lrintf(raw * t->gain);
      }
      continue;
    }
    /* Partie, et rien ne la remplace : elle se tait. Le bruit du PSG est remis par kssplay.c */
    if (d >= MOON_)
      continue; /* déjà masquée dans la puce */
    *out[i] = 0;
  }
}

int ROUTER_moon_voices(ROUTER *r, float out[84]) {
  int i;
  if (!r->targets[MOON_] && !r->targets[WAVE_])
    return 0;
  for (i = 0; i < 84; i++)
    out[i] = (i < 36 ? r->targets[MOON_] >> (i / 2) : r->targets[WAVE_] >> (i / 2 - 18)) & 1 ? r->moon[i] : 0.0f;
  return 1;
}
