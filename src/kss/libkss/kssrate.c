#include "kssrate.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define TAPS 24   /* échantillons de la puce pris en compte pour un qui sort */
#define PHASES 256

struct tagRATE {
  int voices;
  double ratio;            /* échantillons de la puce par échantillon de sortie */
  double at;               /* position du prochain, après le dernier reçu */
  int pos;
  int quiet[RATE_VOICES];  /* zéros d'affilée : une voie muette ne coûte rien */
  float in[RATE_VOICES][TAPS * 2]; /* chaque valeur y est deux fois : les 24 dernières se suivent toujours */
  float table[PHASES + 1][TAPS];
};

RATE *RATE_new(double from, double to, int voices) {
  RATE *r = calloc(1, sizeof(RATE));
  /* on garde ce que la sortie peut rendre, avec un peu de marge */
  const double cut = to < from ? 0.96 * to / from : 0.98;
  int p, t;
  if (!r)
    return NULL;
  r->voices = voices > RATE_VOICES ? RATE_VOICES : voices;
  r->ratio = from / to;
  for (p = 0; p <= PHASES; p++) {
    double sum = 0.0;
    for (t = 0; t < TAPS; t++) {
      const double x = t - (TAPS / 2 - 1) - (double)p / PHASES, a = M_PI * cut * x;
      const double w = (x + TAPS / 2) / TAPS; /* fenêtre de Blackman */
      const double window = w <= 0.0 || w >= 1.0 ? 0.0 : 0.42 - 0.5 * cos(2.0 * M_PI * w) + 0.08 * cos(4.0 * M_PI * w);
      r->table[p][t] = (float)((fabs(a) < 1e-9 ? 1.0 : sin(a) / a) * window);
      sum += r->table[p][t];
    }
    for (t = 0; t < TAPS; t++)
      r->table[p][t] = (float)(r->table[p][t] / sum);
  }
  RATE_reset(r);
  return r;
}

void RATE_delete(RATE *r) { free(r); }

void RATE_reset(RATE *r) {
  int v;
  r->at = 0.0;
  r->pos = 0;
  memset(r->in, 0, sizeof(r->in));
  for (v = 0; v < RATE_VOICES; v++)
    r->quiet[v] = TAPS;
}

void RATE_set_speed(RATE *r, double from, double to) { r->ratio = from / to; }

int RATE_steps(RATE *r) {
  int n;
  r->at += r->ratio;
  n = (int)r->at;
  r->at -= n;
  return n;
}

void RATE_put(RATE *r, const int16_t *in) {
  int v;
  for (v = 0; v < r->voices; v++) {
    if (in[v] != 0)
      r->quiet[v] = 0;
    else if (r->quiet[v] < TAPS)
      r->quiet[v]++;
    r->in[v][r->pos] = r->in[v][r->pos + TAPS] = in[v];
  }
  r->pos = (r->pos + 1) % TAPS;
}

void RATE_get(RATE *r, int16_t *out) {
  const float where = (float)(r->at * PHASES);
  const int p = (int)where;
  const float *a = r->table[p], *b = r->table[p < PHASES ? p + 1 : p], part = where - p;
  float mix[TAPS];
  int v, t;
  for (t = 0; t < TAPS; t++)
    mix[t] = a[t] + (b[t] - a[t]) * part;
  for (v = 0; v < r->voices; v++) {
    const float *in = r->in[v] + r->pos;
    float sum = 0.0f;
    if (r->quiet[v] < TAPS)
      for (t = 0; t < TAPS; t++)
        sum += in[t] * mix[t];
    out[v] = (int16_t)(sum > 32767.0f ? 32767 : sum < -32768.0f ? -32768 : lrintf(sum));
  }
}

/* Une voie coupée garde sa dernière valeur dans ch_out : on repart donc de zéro à chaque fois */
void RATE_calc_opll(RATE *r, OPLL *opll, int16_t out[14]) {
  int n;
  for (n = RATE_steps(r); n > 0; n--) {
    memset(opll->ch_out, 0, sizeof(opll->ch_out));
    OPLL_calc(opll);
    RATE_put(r, opll->ch_out);
  }
  RATE_get(r, out);
}

void RATE_calc_opl(RATE *r, OPL *opl, int16_t out[15]) {
  int n;
  for (n = RATE_steps(r); n > 0; n--) {
    memset(opl->ch_out, 0, sizeof(opl->ch_out));
    OPL_calc(opl);
    RATE_put(r, opl->ch_out);
  }
  RATE_get(r, out);
}
