/* scoreSheet.c : voir scoreSheet.h */
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include "scoreSheet.h"

/* ---------------------------------------------------------------- le pas : la plus petite durée */

static int is_sound(const TRACK_NOTE *note) { return note->note != -1; }

/* La voie joue-t-elle des notes, ou un effet qui change presque à chaque image ? */
static int is_steady(const TRACK_SONG *song, const TRACK_VOICE *voice) {
  int i, quick = 0;
  for (i = 0; i < voice->count; i++)
    quick += song->notes[voice->first + i].length <= 2;
  return quick * 3 < voice->count;
}

enum { LONGEST = 200 };

/* Les durées des notes qui commencent entre deux images */
static int count_lengths(const TRACK_SONG *song, int from, int to, int counts[LONGEST + 1]) {
  int v, i, total = 0;
  memset(counts, 0, (LONGEST + 1) * sizeof(int));
  for (v = 0; v < song->voice_count; v++) {
    const TRACK_VOICE *voice = &song->voices[v];
    if (!is_steady(song, voice))
      continue;
    for (i = 0; i + 1 < voice->count; i++) {
      const TRACK_NOTE *note = &song->notes[voice->first + i];
      if (note->frame >= from && note->frame < to && note->length > 2 && note->length <= LONGEST)
        counts[note->length]++, total++;
    }
  }
  return total;
}

/* Combien de durées sont des multiples de ce pas. Deux fois plus grand vaut un peu mieux, s'il en explique presque autant */
static double judge_step(const int counts[LONGEST + 1], int total, double step) {
  double fit = 0, off = 0;
  int i;
  for (i = 3; i <= LONGEST; i++) {
    const double n = floor(i / step + 0.5), error = fabs(i - n * step);
    if (counts[i] == 0)
      continue;
    if (n >= 1 && error < 0.8)
      fit += counts[i];
    off += counts[i] * fmin(error, 2);
  }
  return total ? (fit - off * 0.12) / total + 0.03 * log2(step) : 0;
}

static double find_step(const int counts[LONGEST + 1], int total) {
  double best = 6, top = -1;
  int tries;
  for (tries = 0; total && tries <= 1850; tries++) {
    const double step = 3 + tries * 0.02, score = judge_step(counts, total, step);
    if (score > top)
      top = score, best = step;
  }
  return best;
}

/* Le tempo est imposé : en combien de pas couper le temps ? beat : sa durée en images. found : le pas deviné.
 * second : une seconde, en images */
static double split_beat(const int counts[LONGEST + 1], int total, double beat, int ternary, double found, double second, int *steps) {
  static const int simple[] = {1, 2, 3, 4, 6, 8, 12, 16}, triple[] = {3, 6, 12, 24};
  const int *sizes = ternary ? triple : simple;
  const int count = ternary ? 4 : 8;
  double best = beat, top = -1e9;
  int i;
  *steps = ternary ? 3 : 1;
  for (i = 0; i < count; i++) {
    double step = beat / sizes[i], score;
    if (step < 2.5 && i)
      break;
    if (fabs(second / (step * sizes[i]) - second / (found * sizes[i])) * 60 <= 0.51)
      step = found; /* « 112 » pour 112,5 : on garde le vrai */
    score = judge_step(counts, total, step);
    if (!ternary && sizes[i] % 3 == 0)
      score -= 0.06; /* les triolets, seulement s'ils servent */
    if (score > top)
      top = score, best = step, *steps = sizes[i];
  }
  return best;
}

/* ---------------------------------------------------------------- un tempo qui change */

/* Le pas au fil du morceau, toutes les HOP images */
enum { HOP = 120, WINDOW = 240, PACES = 230, REACH = 45 };
typedef struct { int count; double *steps; int varies; } PACE;

static double pace_of(int i) { return 3 * pow(1.012, i); } /* de 3 à 46 images, de 1,2 % en 1,2 % */

static int by_size(const void *a, const void *b) { return *(const double *)a < *(const double *)b ? -1 : *(const double *)a > *(const double *)b; }

/* Certains morceaux accélèrent ou ralentissent. On cherche, parmi toutes les façons de faire évoluer le pas, celle qui explique
 * le mieux les durées en changeant le moins possible. Si un pas fixe fait presque aussi bien, c'est lui qui est gardé.
 * *step : le pas de tout le morceau ; en sortie, le plus courant. */
static PACE follow_pace(const TRACK_SONG *song, double *step) {
  PACE pace = {song->frames / HOP + 1, NULL, 0};
  double *score = malloc(pace.count * PACES * sizeof(double)), *sorted = malloc(pace.count * sizeof(double));
  double now[PACES], before[PACES], steady = 0, top;
  uint8_t *from = malloc(pace.count * PACES);
  int w, i, j, best = 0, heard = 0;
  pace.steps = malloc(pace.count * sizeof(double));
  if (score == NULL || sorted == NULL || from == NULL || pace.steps == NULL) {
    free(score), free(sorted), free(from), free(pace.steps);
    pace.steps = NULL;
    return pace;
  }
  for (w = 0; w < pace.count; w++) {
    int counts[LONGEST + 1];
    const int total = count_lengths(song, w * HOP - WINDOW, w * HOP + WINDOW, counts), enough = total >= 6;
    for (i = 0; i < PACES; i++)
      score[w * PACES + i] = enough ? judge_step(counts, total, pace_of(i)) : 0;
    steady += enough ? judge_step(counts, total, *step) : 0;
    heard += enough;
  }
  for (i = 0; i < PACES; i++)
    before[i] = score[i];
  for (w = 1; w < pace.count; w++) {
    for (i = 0; i < PACES; i++) {
      now[i] = -1e9;
      for (j = i > REACH ? i - REACH : 0; j < PACES && j <= i + REACH; j++) {
        const double ratio = pow(1.012, abs(i - j));
        double way = before[j] - fmin(0.04 * abs(i - j), 0.5); /* un changement franc ne coûte pas plus qu'un moyen */
        /* Des notes pointées ou des triolets ressemblent à un autre tempo, mais ce n'en est pas un */
        if (fabs(ratio * 3 - 4) < 0.05 || fabs(ratio * 2 - 3) < 0.05)
          way -= 1;
        if (way > now[i])
          now[i] = way, from[w * PACES + i] = j;
      }
      now[i] += score[w * PACES + i];
    }
    memcpy(before, now, sizeof(now));
  }
  for (i = 1; i < PACES; i++)
    if (before[i] > before[best])
      best = i;
  top = before[best];
  for (w = pace.count - 1; w >= 0; w--) {
    pace.steps[w] = sorted[w] = pace_of(best);
    if (w)
      best = from[w * PACES + best];
  }
  qsort(sorted, pace.count, sizeof(double), by_size);
  pace.varies = heard > 4 && top - steady > 0.12 * heard && sorted[pace.count - 1 - pace.count / 20] > sorted[pace.count / 20] * 1.03;
  if (pace.varies)
    *step = sorted[pace.count / 2];
  else
    for (w = 0; w < pace.count; w++)
      pace.steps[w] = *step;
  free(score);
  free(sorted);
  free(from);
  return pace;
}

static double step_at(const PACE *pace, double frame) {
  const double x = frame / HOP;
  const int i = x < 0 ? 0 : (int)x;
  if (i + 1 >= pace->count)
    return pace->steps[pace->count - 1];
  return pace->steps[i] + (pace->steps[i + 1] - pace->steps[i]) * (x < 0 ? 0 : x - i);
}

/* Combien de pas entre deux images */
static double steps_between(const PACE *pace, double from, double to) {
  double sum = 0;
  while (to - from > HOP / 4) {
    sum += HOP / 4 / step_at(pace, from + HOP / 8);
    from += HOP / 4;
  }
  return sum + (to - from) / step_at(pace, (from + to) / 2);
}

/* ---------------------------------------------------------------- des images aux pas */

typedef struct { int frame, weight; } ONSET;

static int by_frame(const void *a, const void *b) { return ((const ONSET *)a)->frame - ((const ONSET *)b)->frame; }

/* Le tempo n'est pas toujours un nombre entier d'images : on suit le morceau, attaque après attaque */
static int follow_tempo(const TRACK_SONG *song, const PACE *pace, SHEET_POINT *points) {
  ONSET *onsets = malloc((song->note_count + 1) * sizeof(ONSET));
  int v, i, n = 0, count = 0, lost = 0, first = 1;
  double at = 0;
  int frame = 0;
  if (onsets == NULL)
    return 0;
  for (v = 0; v < song->voice_count; v++) {
    const TRACK_VOICE *voice = &song->voices[v];
    if (!is_steady(song, voice) && song->voice_count > 1)
      continue;
    for (i = 0; i < voice->count; i++)
      if (is_sound(&song->notes[voice->first + i]))
        onsets[n++] = (ONSET){song->notes[voice->first + i].frame, 1};
  }
  qsort(onsets, n, sizeof(ONSET), by_frame);
  for (i = 0; i < n; i++) {
    double steps, error, exact, step;
    if (i && onsets[i].frame == onsets[i - 1].frame)
      continue;
    if (first) {
      frame = onsets[i].frame, first = 0;
      points[count++] = (SHEET_POINT){frame, at};
      continue;
    }
    step = step_at(pace, onsets[i].frame);
    exact = steps_between(pace, frame, onsets[i].frame);
    steps = floor(exact + 0.5);
    error = fabs(exact - steps) * step;
    if (steps < 1)
      continue;
    if (error > fmax(1.01, step * 0.2) && ++lost < 12)
      continue; /* une voix en écho, un ornement : elle ne bat pas la mesure */
    lost = 0;
    at += steps;
    frame = onsets[i].frame;
    points[count++] = (SHEET_POINT){frame, at};
  }
  free(onsets);
  return count;
}

static double position(const SHEET_POINT *points, int count, double per_frame, double frame) {
  int low = 0, high = count;
  double part;
  if (count == 0)
    return frame * per_frame;
  if (frame < points[0].frame)
    return points[0].at + (frame - points[0].frame) * per_frame;
  while (high - low > 1) {
    const int middle = (low + high) / 2;
    if (points[middle].frame <= frame) low = middle;
    else high = middle;
  }
  if (low + 1 >= count)
    return points[low].at + (frame - points[low].frame) * per_frame;
  part = (frame - points[low].frame) / (points[low + 1].frame - points[low].frame);
  return points[low].at + part * (points[low + 1].at - points[low].at);
}

/* ---------------------------------------------------------------- le temps et la mesure */

/* À quel point la musique ressemble à elle-même, décalée de lag pas */
static double alike(const double *beats, int count, int lag) {
  double same = 0, all = 1e-9;
  int i;
  if (lag <= 0 || lag >= count)
    return 0;
  for (i = 0; i + lag < count; i++)
    same += beats[i] * beats[i + lag];
  for (i = 0; i < count; i++)
    all += beats[i] * beats[i];
  return same / all * count / (count - lag);
}

typedef struct { int steps, ternary, beats; double score; } METER;

enum { GUESSES = 6 };

/* Les façons vraisemblables de compter, la meilleure d'abord */
static void find_meters(const double *accents, int count, double step, int rate, int loop_steps, METER best[GUESSES]) {
  static const int sizes[] = {1, 2, 3, 4, 6, 8, 12, 16};
  int s, ternary, i;
  for (i = 0; i < GUESSES; i++)
    best[i] = (METER){4, 0, 4, -1};
  for (s = 0; s < 8; s++)
    for (ternary = 0; ternary < 2; ternary++) {
      const int m = sizes[s];
      const double bpm = 60.0 * rate / (step * m), far = log2(bpm / (ternary ? 100 : 122));
      double score = exp(-far * far / (2 * 0.42 * 0.42)), four, three, two;
      int beats;
      if (ternary && m % 3)
        continue;
      four = alike(accents, count, m * 4);
      three = alike(accents, count, m * 3);
      two = alike(accents, count, m * 2);
      score *= 0.2 + (alike(accents, count, m) + two + four) / 3;
      /* Trois par temps est rare : il faut que la musique le montre, et que la boucle le permette */
      if (ternary) {
        const double binary = fmax(alike(accents, count, m * 2 / 3), alike(accents, count, m * 4 / 3));
        score *= alike(accents, count, m) > binary * 1.1 ? 1 : 0.55;
        /* Un temps coupé en deux ou en quatre, pas en trois : ce sont des croches ordinaires */
        if (m > 3 && alike(accents, count, m / 3) < fmax(alike(accents, count, m / 2), m == 6 ? 0 : alike(accents, count, m / 4)) * 1.1)
          score *= 0.2;
        if (loop_steps % 3 != 0)
          score *= 0.4;
      } else if (m % 3 == 0) /* un temps coupé en six ou en douze : le pas est un triolet, mais le reste est ordinaire */
        score *= m > 3 && alike(accents, count, m / 2) > alike(accents, count, m / 3) ? 0.95 : 0.65;
      beats = ternary ? 2 : 4;
      if (!ternary && three > fmax(four, two) * (loop_steps > 0 && loop_steps % (m * 16) == 0 ? 1.5 : 1.2)) /* une boucle de quatre mesures à quatre temps : il faut de bonnes raisons */
        beats = 3;
      if (loop_steps > 0) { /* une boucle est faite de mesures entières, et souvent de quatre, huit ou seize */
        if (loop_steps % (m * 4) == 0 && loop_steps % (m * 3) != 0 && !ternary)
          beats = 4;
        if (loop_steps % (m * 3) == 0 && loop_steps % (m * 4) != 0 && !ternary)
          beats = 3;
        score *= loop_steps % (m * beats) == 0 ? 1.3 : 0.85;
        if (loop_steps % (m * beats * 4) == 0)
          score *= 1.15;
      }
      for (i = GUESSES; i > 0 && score > best[i - 1].score; i--)
        if (i < GUESSES)
          best[i] = best[i - 1];
      if (i < GUESSES)
        best[i] = (METER){m, ternary, beats, score};
    }
}

/* Sur quel temps commence la mesure ? Le premier, sauf si tout dit le contraire */
static int find_downbeat(const double *accents, int count, const METER *meter, int loop_at) {
  const int size = meter->steps * meter->beats;
  int best = 0, b, i;
  double top = -1;
  for (b = 0; b < meter->beats; b++) {
    double sum = b == 0 ? 1.0 : 0;
    double heavy = 0, all = 1e-9;
    for (i = 0; i < count; i++) {
      all += accents[i] * accents[i];
      if (i % size == b * meter->steps)
        heavy += accents[i] * accents[i];
    }
    sum = heavy / all * (b == 0 ? 1.35 : 1) * (loop_at >= 0 && loop_at % size == b * meter->steps ? 1.15 : 1);
    if (sum > top)
      top = sum, best = b;
  }
  return best * meter->steps;
}

/* ---------------------------------------------------------------- la tonalité */

static int find_fifths(const TRACK_SONG *song) {
  /* Ce qu'on attend de chaque degré, en majeur et en mineur (Krumhansl et Kessler) */
  static const double major[12] = {6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88};
  static const double minor[12] = {6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17};
  double heard[12] = {0}, mean = 0, top = -2;
  int i, v, tonic, mode, best = 0;
  for (v = 0; v < song->voice_count; v++)
    if (song->voices[v].chip != TRACK_DRUMS && song->voices[v].chip != TRACK_MOON_WAVE)
      for (i = 0; i < song->voices[v].count; i++) {
        const TRACK_NOTE *note = &song->notes[song->voices[v].first + i];
        if (note->note >= 0 && !SHEET_hit(note, song->voices[v].chip))
          heard[note->note % 12] += fmin(note->held, 60);
      }
  for (i = 0; i < 12; i++)
    mean += heard[i] / 12;
  for (mode = 0; mode < 2; mode++)
    for (tonic = 0; tonic < 12; tonic++) {
      const double *profile = mode ? minor : major;
      double middle = 0, both = 0, x = 1e-9, y = 1e-9, r;
      int fifths;
      for (i = 0; i < 12; i++)
        middle += profile[i] / 12;
      for (i = 0; i < 12; i++) {
        const double p = profile[i] - middle, h = heard[(tonic + i) % 12] - mean;
        both += p * h, x += p * p, y += h * h;
      }
      r = both / sqrt(x * y);
      fifths = (tonic + (mode ? 3 : 0)) * 7 % 12;
      if (fifths > 6)
        fifths -= 12;
      if (r > top)
        top = r, best = fifths;
    }
  return best;
}

/* La note écrite : sept pas par octave, et son altération. On prend les noms les plus proches de la tonalité */
static int spell(int note, int fifths, int *sign) {
  static const int letters[7] = {3, 0, 4, 1, 5, 2, 6}; /* fa do sol ré la mi si */
  int k = note * 7 % 12, letter, natural;
  while (k < fifths - 3) k += 12;
  while (k > fifths + 8) k -= 12;
  letter = ((k + 1) % 7 + 7) % 7;
  *sign = (int)floor((k + 1) / 7.0);
  natural = note - *sign;
  return (natural / 12 - 1) * 7 + letters[letter];
}

static int key_sign(int step, int fifths) {
  static const int order[7] = {1, 3, 5, 0, 2, 4, 6}; /* do est le 2e dièse, ré le 4e... */
  const int rank = order[(step % 7 + 7) % 7];
  if (fifths > 0)
    return rank < fifths;
  return 6 - rank < -fifths ? -1 : 0;
}

/* ---------------------------------------------------------------- les clefs */

static const int kBottom[] = {30, 37, 23, 18, 25, 11, 30}; /* la ligne du bas de chaque clef, en pas depuis do-1 */

static int find_clef(const TRACK_SONG *song, const TRACK_VOICE *voice, int fifths) {
  static const double cost[] = {0, 0.8, 0.8, 0, 1.6, 0.8};
  double top = 1e30;
  int clef, i, best = CLEF_G;
  if (voice->chip == TRACK_DRUMS)
    return CLEF_DRUMS;
  for (clef = CLEF_G; clef < CLEF_DRUMS; clef++) {
    double far = 0;
    int n = 0;
    for (i = 0; i < voice->count; i++) {
      const TRACK_NOTE *note = &song->notes[voice->first + i];
      int sign, place;
      if (note->note < 0 || SHEET_hit(note, voice->chip))
        continue;
      place = spell(note->note, fifths, &sign) - kBottom[clef];
      far += place > 10 ? place - 10 : place < -2 ? -2 - place : fabs(place - 4.0) * 0.05;
      n++;
    }
    far = far / (n ? n : 1) + cost[clef];
    if (far < top)
      top = far, best = clef;
  }
  return best;
}

int SHEET_hit(const TRACK_NOTE *note, int chip) {
  if (chip == TRACK_DRUMS || note->note == -1)
    return 0;
  if (note->note < 0)
    return HIT_SNARE;
  if (note->note > 103)
    return HIT_HAT;
  if (note->falls) /* d'où il part dit lequel c'est */
    return note->note < 50 ? HIT_KICK : note->note < 60 ? HIT_LOW_TOM : note->note < 62 ? HIT_MIDDLE_TOM : HIT_HIGH_TOM;
  return 0;
}

/* ---------------------------------------------------------------- les durées écrites */

typedef struct { int length; uint8_t value, dots, triplet; } VALUE;

static const VALUE kValues[] = {{288, 0, 1, 0}, {192, 0, 0, 0}, {144, 1, 1, 0}, {96, 1, 0, 0}, {72, 2, 1, 0}, {48, 2, 0, 0},
    {36, 3, 1, 0}, {32, 2, 0, 1}, {24, 3, 0, 0}, {18, 4, 1, 0}, {16, 3, 0, 1}, {12, 4, 0, 0}, {9, 5, 1, 0}, {8, 4, 0, 1},
    {6, 5, 0, 0}, {4, 5, 0, 1}, {3, 6, 0, 0}, {2, 6, 0, 1}, {1, 6, 0, 0}};

/* La plus grande valeur qui peut s'écrire ici, à in dans la mesure, sans cacher les temps */
static const VALUE *fit_value(int in, int left, int beat, int measure, int rest) {
  const int into = in % beat, room = beat - into;
  int i;
  for (i = 0;; i++) {
    const VALUE *v = &kValues[i];
    if (v->length == 1)
      return v;
    if (v->length > left)
      continue;
    if (v->length % 3 != 0 && v->length != 1 && in % 3 == 0 && left % 3 == 0 && !v->triplet && v->length < 48)
      continue;
    if (v->triplet && in % 3 == 0 && left % 3 == 0)
      continue; /* tout ce qui n'est pas un triolet est un multiple de trois */
    if (v->length <= room) {
      if (rest && v->dots && v->length < beat)
        continue; /* un silence pointé dans un temps se lit mal */
      if (!v->triplet && !v->dots && v->length < beat && beat == QUARTER && into % v->length && into % (v->length / 2 ? v->length / 2 : 1))
        continue;
      return v;
    }
    if (into == 0 && v->length % beat == 0) {
      /* Plusieurs temps : pas à cheval sur le milieu d'une mesure à quatre temps, sauf en partant du début */
      if (measure == beat * 4 && in % (beat * 2) != 0 && v->length > beat && (rest || v->length != beat * 2))
        continue;
      if (rest && in + v->length > measure)
        continue;
      return v;
    }
    /* La syncope toute simple : croche, noire, croche */
    if (!rest && beat == QUARTER && v->length == QUARTER && into == QUARTER / 2 && (in + v->length) / (beat * 2) == in / (beat * 2))
      return v;
  }
}

/* ---------------------------------------------------------------- assembler */

typedef struct { SHEET *sheet; int room, failed; } BUILDER;

static SHEET_ITEM *new_item(BUILDER *b) {
  SHEET *s = b->sheet;
  if (s->item_count == b->room) {
    SHEET_ITEM *more = realloc(s->items, (b->room * 2 + 256) * sizeof(SHEET_ITEM));
    if (more == NULL) {
      b->failed = 1;
      return NULL;
    }
    s->items = more;
    b->room = b->room * 2 + 256;
  }
  memset(&s->items[s->item_count], 0, sizeof(SHEET_ITEM));
  return &s->items[s->item_count++];
}

static int measure_of(const SHEET *s, int at) {
  if (at < s->start)
    return 0;
  return (at - s->start) / s->measure + (s->start > 0);
}

int SHEET_measure(const SHEET *s, int n) {
  if (s->start > 0)
    return n == 0 ? 0 : s->start + (n - 1) * s->measure;
  return n * s->measure;
}

int SHEET_measure_count(const SHEET *s) { return measure_of(s, s->end > 0 ? s->end - 1 : 0) + 1; }

/* Une note, ou un silence si note vaut NULL, coupée aux barres de mesure et là où il faut */
static void write_span(BUILDER *b, int at, int end, const TRACK_NOTE *note, int clef, int hit, int until) {
  SHEET *s = b->sheet;
  while (at < end && !b->failed) {
    const int measure = measure_of(s, at), first = SHEET_measure(s, measure), next = SHEET_measure(s, measure + 1);
    const int shift = s->start > 0 && measure == 0 ? s->measure - s->start : 0; /* une levée se compte depuis la fin */
    const int stop = end < next ? end : next;
    const VALUE *v = fit_value(at - first + shift, stop - at, s->beat, s->measure, note == NULL);
    SHEET_ITEM *item = new_item(b);
    if (item == NULL)
      return;
    item->at = at;
    item->length = v->length;
    item->measure = measure;
    item->value = v->value;
    item->dots = v->dots;
    item->triplet = v->triplet;
    if (note == NULL && at == first && end >= next && next - first == s->measure)
      item->length = next - first, item->value = 0, item->dots = 0, item->triplet = 0; /* la pause d'une mesure entière */
    if (note) {
      item->from = note->frame;
      item->until = until;
      if (hit) { /* une croix : du bruit, ou plus haut un claquement comme un charleston. Les toms ont une vraie tête */
        item->heads = 1;
        item->place[0] = hit == HIT_SNARE ? 5 : hit == HIT_HAT ? 9 : hit == HIT_KICK ? 1 : hit == HIT_LOW_TOM ? 3 : hit == HIT_MIDDLE_TOM ? 6 : 7;
        item->head[0] = hit == HIT_SNARE || hit == HIT_HAT ? HEAD_X : HEAD_NOTE;
        item->sign[0] = SIGN_NONE;
      } else if (clef == CLEF_DRUMS) {
        /* Grosse caisse en bas, caisse claire au milieu, cymbales en haut */
        static const int8_t places[5] = {9, 10, 6, 5, 1};
        int i;
        for (i = 4; i >= 0; i--)
          if (note->note >> i & 1) {
            item->place[item->heads] = places[i];
            item->sign[item->heads] = SIGN_NONE;
            item->head[item->heads++] = i < 2 ? HEAD_X : HEAD_NOTE;
          }
        if (item->heads == 0)
          item->heads = 1, item->place[0] = 5, item->sign[0] = SIGN_NONE;
      } else {
        int sign;
        item->heads = 1;
        item->place[0] = spell(note->note, s->fifths, &sign) - kBottom[clef];
        item->sign[0] = sign;
      }
      item->tied = at + item->length < end;
    }
    at += item->length;
  }
}

/* Les altérations à écrire, les queues et les barres */
static void finish_voice(SHEET *s, SHEET_VOICE *voice, int *beams) {
  int8_t now[128];
  int i, j, measure = -1;
  SHEET_ITEM *items = s->items + voice->first;
  voice->low = 0, voice->high = 8;
  for (i = 0; i < voice->count; i++) {
    SHEET_ITEM *item = &items[i];
    if (item->measure != measure)
      memset(now, SIGN_NONE, sizeof(now)), measure = item->measure;
    for (j = 0; j < item->heads; j++) {
      const int step = item->place[j] + kBottom[voice->clef], sign = item->sign[j];
      if (item->place[j] < voice->low) voice->low = item->place[j];
      if (item->place[j] > voice->high) voice->high = item->place[j];
      if (sign == SIGN_NONE || step < 0 || step > 127)
        continue;
      if ((now[step] == SIGN_NONE ? key_sign(step, s->fifths) : now[step]) == sign)
        item->sign[j] = SIGN_NONE;
      now[step] = sign;
      if (i && items[i - 1].tied)
        item->sign[j] = SIGN_NONE; /* la liaison la prolonge */
    }
    item->up = item->heads && item->place[0] + item->place[item->heads - 1] < 8;
    if (voice->clef == CLEF_DRUMS)
      item->up = 1;
  }
  for (i = 0; i < voice->count; i = j) {
    const int first = SHEET_measure(s, items[i].measure), shift = s->start > 0 && items[i].measure == 0 ? s->measure - s->start : 0;
    int sum = 0, heads = 0, k;
    j = i + 1;
    if (items[i].heads == 0 || items[i].value < 3)
      continue;
    while (j < voice->count && items[j].heads && items[j].value >= 3 && items[j].measure == items[i].measure &&
           (items[j].at - first + shift) / s->beat == (items[i].at - first + shift) / s->beat)
      j++;
    if (j - i < 2)
      continue;
    ++*beams;
    for (k = i; k < j; k++) {
      sum += items[k].place[0] + items[k].place[items[k].heads - 1], heads += 2;
      items[k].beam = *beams;
    }
    for (k = i; k < j; k++)
      items[k].up = voice->clef == CLEF_DRUMS || sum < heads * 4;
  }
}

void SHEET_delete(SHEET *s) {
  if (s) {
    free(s->items);
    free(s->points);
  }
  free(s);
}

double SHEET_at(const SHEET *s, double frame) { return position(s->points, s->point_count, s->per_frame, frame); }

double SHEET_frame(const SHEET *s, double at) {
  int low = 0, high = s->point_count;
  if (high == 0)
    return at / s->per_frame;
  if (at < s->points[0].at)
    return s->points[0].frame + (at - s->points[0].at) / s->per_frame;
  while (high - low > 1) {
    const int middle = (low + high) / 2;
    if (s->points[middle].at <= at) low = middle;
    else high = middle;
  }
  if (low + 1 >= s->point_count || s->points[low + 1].at <= s->points[low].at)
    return s->points[low].frame + (at - s->points[low].at) / s->per_frame;
  return s->points[low].frame + (at - s->points[low].at) * (s->points[low + 1].frame - s->points[low].frame) / (s->points[low + 1].at - s->points[low].at);
}

static void slide(SHEET *s, double by) {
  int i;
  for (i = 0; i < s->point_count; i++)
    s->points[i].at += by;
}

/* Une voix en écho joue tout un peu à côté du temps. De combien, dans une double croche ? 0 : elle est en place.
 * voice : NULL, tout le morceau */
static int find_delay(const SHEET *s, const TRACK_SONG *song, const TRACK_VOICE *only, int unit, double needed) {
  int hits[12] = {0}, total = 0, v, i, best = 0;
  const int slots = unit > 0 && 12 % unit == 0 ? 12 / unit : 1;
  if (slots < 2)
    return 0;
  for (v = 0; v < song->voice_count; v++) {
    const TRACK_VOICE *voice = &song->voices[v];
    if ((only && voice != only) || !is_steady(song, voice))
      continue;
    for (i = 0; i < voice->count; i++)
      if (is_sound(&song->notes[voice->first + i])) {
        const int slot = (int)floor(SHEET_at(s, song->notes[voice->first + i].frame) / unit + 0.5);
        hits[(slot % slots + slots) % slots]++, total++;
      }
  }
  for (i = 1; i < slots; i++)
    if (hits[i] > hits[best])
      best = i;
  if (best == 0 || total < 4 || hits[best] < total * needed)
    return 0;
  return (best * 2 > slots ? best - slots : best) * unit; /* en avance, si c'est plus court */
}

typedef struct { int at, end, until; const TRACK_NOTE *note; } SPAN;

/* Dans l'ordre. Au même endroit : le bruit d'abord, puis le plus grave */
static int by_place(const void *a, const void *b) {
  const SPAN *x = a, *y = b;
  if (x->at != y->at)
    return x->at - y->at;
  if (x->note->note != y->note->note)
    return x->note->note - y->note->note;
  if (x->note->volume != y->note->volume)
    return y->note->volume - x->note->volume;
  return x->note < y->note ? -1 : x->note > y->note;
}

/* Les notes d'une voix, ou ses percussions, posées sur la grille */
static int find_spans(const SHEET *s, const TRACK_SONG *song, const TRACK_VOICE *from, int hits, int unit, int grid, SPAN *spans) {
  const int delay = find_delay(s, song, from, unit, 0.7);
  int i, n = 0;
#define PLACE(frame) ((int)floor((SHEET_at(s, frame) - delay) / grid + 0.49) * grid) /* pile entre deux : la première */
  for (i = 0; i < from->count; i++) {
    const TRACK_NOTE *note = &song->notes[from->first + i];
    int start = PLACE(note->frame);
    if (start < 0)
      start = 0;
    if (!is_sound(note) || (SHEET_hit(note, from->chip) != 0) != hits) {
      if (n && spans[n - 1].end > start)
        spans[n - 1].end = start > spans[n - 1].at ? start : spans[n - 1].at + grid;
      continue;
    }
    /* Deux notes sur le même pas : la plus longue compte, l'autre était un ornement */
    if (n && spans[n - 1].at >= start) {
      if (spans[n - 1].note->length >= note->length)
        continue;
      start = spans[n - 1].at, n--;
    }
    if (n && spans[n - 1].end > start)
      spans[n - 1].end = start;
    spans[n].at = start;
    spans[n].note = note;
    spans[n].until = note->frame + note->held;
    /* Un son un peu court reste une note entière ; la moitié ou moins, et on écrit le silence */
    spans[n].end = PLACE(note->frame + (note->held * 2 > note->length ? note->length : note->held));
    if (spans[n].end <= start)
      spans[n].end = start + grid;
    n++;
  }
#undef PLACE
  return n;
}

static void write_voice(BUILDER *b, const TRACK_VOICE *from, const SPAN *spans, int n, int number, int clef, int *beams) {
  SHEET *s = b->sheet;
  SHEET_VOICE *to = &s->voices[s->voice_count];
  int i, at = 0;
  if (n == 0)
    return;
  to->chip = from->chip;
  to->number = number;
  to->clef = clef;
  to->first = s->item_count;
  for (i = 0; i < n; i++) {
    const int end = spans[i].end < s->end ? spans[i].end : s->end;
    if (spans[i].at >= s->end)
      break;
    if (spans[i].at > at)
      write_span(b, at, spans[i].at, NULL, clef, 0, 0);
    write_span(b, spans[i].at, end, spans[i].note, clef, number == 0 ? SHEET_hit(spans[i].note, from->chip) : 0, spans[i].until);
    at = end > spans[i].at ? end : spans[i].at;
  }
  if (at < s->end)
    write_span(b, at, s->end, NULL, clef, 0, 0);
  to->count = s->item_count - to->first;
  if (!b->failed)
    finish_voice(s, to, beams);
  s->voice_count++;
}

/* guess : quelle façon de compter essayer. *score : ce qu'elle vaut, avant de l'avoir écrite. -1 : il n'y en a plus */
/* Les attaques tombent-elles toutes sur une grille de ce pas, d'un bout à l'autre ? De 0 à 1 */
static double on_grid(const TRACK_SONG *song, double step) {
  double x = 0, y = 0;
  int v, i, count = 0;
  for (v = 0; v < song->voice_count; v++)
    for (i = 0; is_steady(song, &song->voices[v]) && i < song->voices[v].count; i++) {
      const TRACK_NOTE *note = &song->notes[song->voices[v].first + i];
      if (!is_sound(note))
        continue;
      x += cos(note->frame * 2 * M_PI / step);
      y += sin(note->frame * 2 * M_PI / step);
      count++;
    }
  return count ? sqrt(x * x + y * y) / count : 0;
}

/* Une petite erreur sur le pas, et une longue boucle en compte quelques-uns de trop : on essaie aussi les nombres voisins */
static int steps_in_loop(const TRACK_SONG *song, int turn, int steps) {
  int i, best = steps;
  double top = on_grid(song, turn / (double)steps) + 0.1;
  for (i = (int)ceil(steps * 0.985); i <= steps * 1.015; i++) {
    const double fit = on_grid(song, turn / (double)i);
    if (fit > top)
      top = fit, best = i;
  }
  return best;
}

static SHEET *write_sheet(const TRACK_SONG *song, int rate, const SHEET_CHOICE *choice, int guess, double *score) {
  static const SHEET_CHOICE automatic = {0, 0, 0, 0, -1};
  int counts[LONGEST + 1], total, grid;
  SHEET *s;
  BUILDER b = {NULL, 0, 0};
  SPAN *spans = NULL;
  double *accents = NULL, *snares = NULL, step, found;
  PACE pace = {0, NULL, 0};
  METER meter, meters[GUESSES];
  int v, i, count, loop_steps = 0, loop_at = -1, beams = 0, hits = 0, after = -1, unit, last_frame, first_frame;

  if (song == NULL || song->note_count == 0 || (s = calloc(1, sizeof(*s))) == NULL)
    return NULL;
  b.sheet = s;
  s->loop = -1;
  s->points = malloc((song->note_count + 2) * sizeof(SHEET_POINT));
  spans = malloc((song->note_count + 1) * sizeof(SPAN));
  if (s->points == NULL || spans == NULL)
    goto failed;

  /* 1. Le pas, corrigé par la longueur de la boucle : elle en contient un nombre entier */
  if (choice == NULL)
    choice = &automatic;
  total = count_lengths(song, 0, song->frames, counts);
  step = find_step(counts, total);
  pace = follow_pace(song, &step);
  found = step;
  if (pace.steps == NULL)
    goto failed;
  s->varies = pace.varies;
  if (!pace.varies && song->loop >= 0 && song->frames - song->loop > rate) {
    const int turn = song->frames - song->loop, steps = (int)floor(turn / step + 0.5);
    if (fabs(turn / (double)steps - step) < step * 0.02) {
      loop_steps = steps_in_loop(song, turn, steps);
      step = turn / (double)loop_steps;
    }
  }
  meter = (METER){4, 0, 4, 1};
  if (choice->tempo > 0) {
    const int ternary = choice->bottom == 8 && choice->top % 3 == 0;
    const double old = step;
    step = split_beat(counts, total, 60.0 * rate / choice->tempo * (ternary ? 1.5 : 1), ternary, step, rate, &meter.steps);
    meter.ternary = ternary;
    if (step != old)
      loop_steps = 0;
  }
  for (i = 0; i < pace.count; i++)
    pace.steps[i] *= step / found;
  s->point_count = follow_tempo(song, &pace, s->points);
  if (s->point_count == 0)
    goto failed;
  /* La boucle dit combien de pas elle contient. Si, à force de suivre les attaques, on n'en trouve pas autant, c'est que des
   * voix en écho ont fait glisser le compte : le tempo ne bouge pas, on le suit sans elles */
  if (!pace.varies && loop_steps > 0 && on_grid(song, step) > 0.5 && fabs(position(s->points, s->point_count, 1 / step, song->frames) - position(s->points, s->point_count, 1 / step, song->loop) - loop_steps) > 0.6) {
    const SHEET_POINT start = s->points[0];
    const double apart = fmax(16, ceil((song->frames - start.frame) / step / song->note_count) + 1);
    s->point_count = 0;
    for (i = 0; i <= song->note_count && start.frame + i * apart * step <= song->frames; i++)
      s->points[s->point_count++] = (SHEET_POINT){(int)floor(start.frame + i * apart * step + 0.5), start.at + i * apart};
  }
  if (pace.varies && song->loop >= 0 && song->frames - song->loop > rate) /* on les compte, attaque après attaque */
    loop_steps = (int)floor(position(s->points, s->point_count, 1 / step, song->frames) - position(s->points, s->point_count, 1 / step, song->loop) + 0.5);

  /* 2. Ce qui pèse sur chaque pas */
  last_frame = song->frames;
  count = (int)ceil(position(s->points, s->point_count, 1 / step, last_frame)) + 1;
  if (count < 1 || count > 200000 || (accents = calloc(count + 1, sizeof(double))) == NULL ||
      (snares = calloc(count + 1, sizeof(double))) == NULL)
    goto failed;
  for (v = 0; v < song->voice_count; v++) {
    const TRACK_VOICE *voice = &song->voices[v];
    if (!is_steady(song, voice))
      continue;
    for (i = 0; i < voice->count; i++) {
      const TRACK_NOTE *note = &song->notes[voice->first + i];
      const int at = (int)floor(position(s->points, s->point_count, 1 / step, note->frame) + 0.5);
      double weight;
      if (!is_sound(note) || at < 0 || at >= count)
        continue;
      weight = 1 + 0.5 * fmin(note->length / step, 8) / 8;
      if (voice->chip == TRACK_DRUMS)
        weight += note->note & 0x10 ? 1.5 : note->note & 8 ? 0.7 : 0; /* la grosse caisse */
      else if (note->note > 0 && note->note < 48)
        weight += 0.8; /* la basse, ou une grosse caisse du PSG */
      accents[at] += weight;
      if (note->note == -2 || (voice->chip == TRACK_DRUMS && note->note & 8))
        snares[at] = 1;
    }
  }
  if (song->loop >= 0 && song->frames - song->loop > rate)
    loop_at = (int)floor(position(s->points, s->point_count, 1 / step, song->loop) + 0.5);
  if (choice->tempo <= 0) {
    find_meters(accents, count, step, rate, loop_steps, meters);
    meter = meters[guess];
    /* La caisse claire tombe d'habitude sur le deuxième et le quatrième temps. Pile entre deux temps, c'est qu'on compte deux
     * fois trop lentement */
    if (!meter.ternary && meter.steps % 2 == 0 && 120.0 * rate / (step * meter.steps) <= 210) {
      double between = 0, all = 0;
      for (i = 0; i < count; i++) {
        all += snares[i];
        if (i % meter.steps == meter.steps / 2)
          between += snares[i];
      }
      if (all >= 12 && between > all * 0.7)
        meter.steps /= 2;
    }
  }
  *score = meter.score;
  if (meter.score <= 0)
    goto failed;
  s->beat = meter.ternary ? 72 : QUARTER;
  s->measure = s->beat * meter.beats;
  s->top = meter.ternary ? meter.beats * 3 : meter.beats;
  s->bottom = meter.ternary ? 8 : 4;
  if (choice->tempo > 0 && choice->top > 0) {
    s->top = choice->top;
    s->bottom = choice->bottom;
    s->measure = choice->top * QUARTER * 4 / choice->bottom;
    meter.beats = s->measure / s->beat > 0 ? s->measure / s->beat : 1;
  }
  s->step = step;
  s->tempo = 60.0 * rate / (step * meter.steps);
  unit = s->beat / meter.steps;
  s->start = s->measure % s->beat ? 0 : find_downbeat(accents, count, &meter, loop_at) * unit;
  s->per_frame = unit / step;
  for (i = 0; i < s->point_count; i++)
    s->points[i].at *= unit;
  if (choice->first >= 0) { /* « la mesure commence ici » : cette note tombe pile sur une barre */
    const double at = SHEET_at(s, choice->first), square = floor(at / unit + 0.5) * unit;
    slide(s, square - at);
    s->start = (((int)square % s->measure) + s->measure) % s->measure;
  } else
    slide(s, -find_delay(s, song, NULL, unit, 0.6));
  if (loop_at >= 0) {
    loop_at = (int)floor(SHEET_at(s, song->loop) / unit + 0.5);
    if (loop_at < 0)
      loop_at = 0;
  }
  s->finest = grid = choice->finest > 0 ? choice->finest : unit;
  /* Un effet joué avant la première note bien rythmée : on ajoute des mesures devant */
  first_frame = song->frames;
  for (i = 0; i < song->note_count; i++)
    if (is_sound(&song->notes[i]) && song->notes[i].frame < first_frame)
      first_frame = song->notes[i].frame;
  if (SHEET_at(s, first_frame) < -unit / 2.0) {
    const int lead = (int)ceil(-SHEET_at(s, first_frame) / s->measure) * s->measure;
    slide(s, lead);
    loop_at += loop_at >= 0 ? lead / unit : 0;
  }
  s->end = (int)ceil(SHEET_at(s, last_frame) / unit - 0.5) * unit;
  if (s->end % grid)
    s->end += grid - s->end % grid;
  if (loop_at >= 0 && song->frames - song->loop >= rate)
    s->loop = loop_at < 0 ? 0 : loop_at * unit;
  s->fifths = find_fifths(song);

  /* 3. Chaque voix. Les percussions que le PSG glisse entre les notes ont leur portée, juste après les siennes */
  for (v = 0; v < song->voice_count; v++) {
    if (song->voices[v].chip == TRACK_PSG)
      after = v;
    for (i = 0; i < song->voices[v].count; i++)
      hits += SHEET_hit(&song->notes[song->voices[v].first + i], song->voices[v].chip) != 0;
  }
  for (v = 0; v < song->voice_count && !b.failed; v++) {
    const TRACK_VOICE *from = &song->voices[v];
    write_voice(&b, from, spans, find_spans(s, song, from, 0, unit, grid, spans), from->number, find_clef(song, from, s->fifths), &beams);
    if (hits && v == (after < 0 ? song->voice_count - 1 : after)) {
      const TRACK_VOICE drums = {TRACK_PSG, 0, 0, 0};
      int n = 0, j;
      for (i = 0; i < song->voice_count; i++)
        n += find_spans(s, song, &song->voices[i], 1, unit, grid, spans + n);
      qsort(spans, n, sizeof(SPAN), by_place);
      for (i = j = 0; i < n; i++) /* ensemble : une seule croix */
        if (j == 0 || spans[j - 1].at != spans[i].at)
          spans[j++] = spans[i];
      n = j;
      /* Un coup n'a pas de durée : il va jusqu'au suivant ou au bout du temps, et on évite des silences inutiles */
      for (i = 0; i < n; i++) {
        const int first = SHEET_measure(s, measure_of(s, spans[i].at)), shift = s->start > 0 && first == 0 ? s->measure - s->start : 0;
        spans[i].end = spans[i].at + s->beat - (spans[i].at - first + shift) % s->beat;
        if (i + 1 < n && spans[i].end > spans[i + 1].at)
          spans[i].end = spans[i + 1].at;
      }
      write_voice(&b, &drums, spans, n, 0, CLEF_DRUMS, &beams);
    }
  }
  if (b.failed || s->voice_count == 0)
    goto failed;
  free(accents);
  free(snares);
  free(spans);
  free(pace.steps);
  return s;
failed:
  free(accents);
  free(snares);
  free(spans);
  free(pace.steps);
  SHEET_delete(s);
  return NULL;
}

SHEET *SHEET_new(const TRACK_SONG *song, int rate, const SHEET_CHOICE *choice) {
  SHEET *best = NULL;
  double top = 0, first = 0;
  int guess;
  for (guess = 0; guess < GUESSES; guess++) {
    double score = -1, ties = 0, notes = 0, value;
    SHEET *sheet = write_sheet(song, rate, choice, guess, &score);
    int i;
    if (sheet == NULL)
      break;
    if (choice && choice->tempo > 0)
      return sheet; /* c'est décidé */
    for (i = 0; i < sheet->item_count; i++) {
      const SHEET_ITEM *item = &sheet->items[i];
      if (item->heads == 0)
        continue;
      ties += item->tied ? 1 : 0;
      ties += item->value > 5 || item->triplet ? 0.15 : 0;
      ties += item->dots && item->length % sheet->beat ? 0.2 : 0;
      notes += !item->tied;
    }
    /* La bonne façon de compter est aussi celle qui s'écrit le plus simplement */
    value = score * exp(-3.5 * ties / (notes + 1));
    if (guess == 0)
      first = score;
    if (best == NULL || value > top) {
      SHEET_delete(best);
      best = sheet, top = value;
    } else
      SHEET_delete(sheet);
    if (score < first * 0.25)
      break;
  }
  return best;
}
