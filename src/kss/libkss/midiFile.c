/* midiFile.c : voir midiFile.h */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include "midiFile.h"
#include "kssroute.h"

enum { TICKS = 480 }; /* par noire */

/* ---------------------------------------------------------------- écrire des octets */

typedef struct { uint8_t *data; uint32_t count, room; int failed; } BYTES;

static void put_byte(BYTES *b, int v) {
  if (b->count == b->room) {
    uint8_t *more = realloc(b->data, b->room * 2 + 1024);
    if (more == NULL) {
      b->failed = 1;
      return;
    }
    b->data = more;
    b->room = b->room * 2 + 1024;
  }
  b->data[b->count++] = (uint8_t)v;
}

static void put_number(BYTES *b, uint32_t v, int size) {
  while (size-- > 0)
    put_byte(b, v >> (size * 8) & 0xFF);
}

/* ---------------------------------------------------------------- les événements d'une piste, dans n'importe quel ordre */

typedef struct { int at, rank, order, size; uint8_t data[4]; char *text; } EVENT;
typedef struct { EVENT *events; int count, room, failed; } TRACK;

/* rank : au même instant, on relâche d'abord les notes, puis viennent les réglages, puis les nouvelles notes */
enum { RANK_OFF, RANK_SET, RANK_ON };

static EVENT *add_event(TRACK *t, int at, int rank) {
  EVENT *e;
  if (t->count == t->room) {
    EVENT *more = realloc(t->events, (t->room * 2 + 256) * sizeof(EVENT));
    if (more == NULL) {
      t->failed = 1;
      return NULL;
    }
    t->events = more;
    t->room = t->room * 2 + 256;
  }
  e = &t->events[t->count];
  memset(e, 0, sizeof(*e));
  e->at = at < 0 ? 0 : at;
  e->rank = rank;
  e->order = t->count++;
  return e;
}

static void add_message(TRACK *t, int at, int rank, int status, int one, int two) {
  EVENT *e = add_event(t, at, rank);
  if (e == NULL)
    return;
  e->data[0] = status, e->data[1] = one & 127, e->data[2] = two & 127;
  e->size = (status & 0xF0) == 0xC0 ? 2 : 3;
}

/* Un message « meta » : FF type longueur contenu */
static void add_meta(TRACK *t, int at, int type, const void *data, int size) {
  EVENT *e = add_event(t, at, RANK_SET);
  if (e == NULL)
    return;
  if ((e->text = malloc(size + 1)) == NULL) {
    t->failed = 1;
    return;
  }
  memcpy(e->text, data, size);
  e->data[0] = 0xFF, e->data[1] = type;
  e->size = size;
}

static int by_time(const void *a, const void *b) {
  const EVENT *x = a, *y = b;
  if (x->at != y->at)
    return x->at < y->at ? -1 : 1;
  if (x->rank != y->rank)
    return x->rank - y->rank;
  return x->order - y->order;
}

static void put_delta(BYTES *b, uint32_t v) {
  int shift = 21;
  while (shift > 0 && v >> shift == 0)
    shift -= 7;
  for (; shift >= 0; shift -= 7)
    put_byte(b, (v >> shift & 127) | (shift ? 128 : 0));
}

static void put_track(BYTES *b, TRACK *t, int end) {
  const uint32_t start = b->count;
  int i, j, at = 0;
  qsort(t->events, t->count, sizeof(EVENT), by_time);
  put_number(b, 0x4D54726B, 4); /* MTrk */
  put_number(b, 0, 4);
  for (i = 0; i < t->count; i++) {
    const EVENT *e = &t->events[i];
    put_delta(b, e->at - at);
    at = e->at;
    if (e->text) {
      put_byte(b, 0xFF);
      put_byte(b, e->data[1]);
      put_delta(b, e->size);
      for (j = 0; j < e->size; j++)
        put_byte(b, (uint8_t)e->text[j]);
    } else
      for (j = 0; j < e->size; j++)
        put_byte(b, e->data[j]);
    free(e->text);
  }
  put_delta(b, end > at ? end - at : 0);
  put_number(b, 0xFF2F00, 3);
  if (!b->failed) {
    const uint32_t size = b->count - start - 8;
    for (i = 0; i < 4; i++)
      b->data[start + 4 + i] = size >> ((3 - i) * 8) & 0xFF;
  }
  b->failed |= t->failed;
  free(t->events);
  memset(t, 0, sizeof(*t));
}

/* ---------------------------------------------------------------- la musique */

/* Le PSG et la FM comptent en décibels, la SCC en amplitude. Une vélocité MIDI vaut 40 log : 127 est le plus fort */
static int velocity_of(const TRACK_NOTE *note, int chip) {
  double v;
  if (note->volume > 15)
    return 110; /* l'enveloppe du PSG */
  v = chip == TRACK_SCC ? 127 * sqrt(note->volume / 15.0) : 127 * pow(10, (note->volume - 15) * 3 / 40.0);
  return v < 12 ? 12 : v > 127 ? 127 : (int)(v + 0.5);
}

static int program_of(const TRACK_NOTE *note, int chip) { /* 1 à 128 */
  switch (chip) {
  case TRACK_OPLL: return note->tone ? ROUTE_program_like(note->tone) : 82; /* le sien, qu'on ne connaît pas : une dent de scie */
  case TRACK_PSG: return 81;                                              /* une onde carrée */
  case TRACK_SCC: return 80;                                              /* un ocarina, tout rond */
  case TRACK_MOON_WAVE: return 1;
  default: return 5;                                                      /* un piano électrique FM */
  }
}

static const char *voice_name(int chip) {
  static const char *names[] = {"PSG", "SCC", "OPLL", "DRUM", "OPL", "FM", "W"};
  return names[chip];
}

static int tick_of(const SHEET *sheet, int shift, int frame) {
  return (int)floor((fmax(0, SHEET_at(sheet, frame)) + shift) * TICKS / QUARTER + 0.5);
}

/* Où commence cette mesure. La première est au début, même avec une levée */
static int bar(const SHEET *sheet, int n, int shift) {
  return n <= 0 ? 0 : (int)floor((SHEET_measure(sheet, n) + shift) * (double)TICKS / QUARTER + 0.5);
}

/* Entre ces deux moments, entend-on les mêmes notes qu'un tour plus tard ? */
static int same_music(const TRACK_SONG *song, const SHEET *sheet, int shift, int from, int to, int turn) {
  const int near = TICKS / 12;
  int v;
  for (v = 0; v < song->voice_count; v++) {
    const TRACK_NOTE *notes = song->notes + song->voices[v].first;
    const int count = song->voices[v].count;
    int i = 0, j = 0;
    for (;; i++, j++) {
      while (i < count && (notes[i].note == -1 || notes[i].volume == 0 || tick_of(sheet, shift, notes[i].frame) < from - near))
        i++;
      while (j < count && (notes[j].note == -1 || notes[j].volume == 0 || tick_of(sheet, shift, notes[j].frame) < from + turn - near))
        j++;
      {
        const int a = i < count ? tick_of(sheet, shift, notes[i].frame) : to, b = j < count ? tick_of(sheet, shift, notes[j].frame) - turn : to;
        if (a >= to - near && b >= to - near)
          break;
        if (abs(a - b) > near || i >= count || j >= count || notes[i].note != notes[j].note || abs(notes[i].volume - notes[j].volume) > 1)
          return 0;
      }
    }
  }
  return 1;
}

/* Une voix sans aucune note, rien que des percussions : elle n'a pas besoin de sa piste */
static int only_hits(const TRACK_SONG *song, const TRACK_VOICE *voice) {
  int i, hits = 0;
  for (i = 0; i < voice->count; i++) {
    const TRACK_NOTE *note = &song->notes[voice->first + i];
    if (SHEET_hit(note, voice->chip))
      hits++;
    else if (note->note != -1)
      return 0;
  }
  return hits;
}

typedef struct { int from, to, hit, velocity; } HIT;

static int by_moment(const void *a, const void *b) {
  const HIT *x = a, *y = b;
  return x->from != y->from ? x->from - y->from : x->hit != y->hit ? x->hit - y->hit : y->velocity - x->velocity;
}

uint8_t *MIDI_write(const TRACK_SONG *song, const SHEET *sheet, int rate, int most, const char *title, uint32_t *size) {
  static const uint8_t hits[5] = {42, 49, 45, 38, 36}; /* charleston, cymbale, tom, caisse claire, grosse caisse */
  static const double kTick = TICKS / (double)QUARTER;
  BYTES b = {NULL, 0, 0, 0};
  TRACK t = {NULL, 0, 0, 0};
  uint8_t data[8];
  HIT *struck = NULL;
  int struck_count = 0, tracks = 1;
  int v, i, end_frame, end, looped = -1, shift, channel = 0, measures, tempo = 0;
  double drift = 0;
  char name[32];

  *size = 0;
  if (song == NULL || sheet == NULL || song->note_count == 0 || sheet->point_count == 0)
    return NULL;
  end_frame = song->loop < 0 && most > 0 && most < song->frames ? most : song->frames;
  shift = sheet->start > 0 ? sheet->measure - sheet->start : 0; /* une levée : on commence au milieu d'une mesure */
#define TICK(frame) tick_of(sheet, shift, frame)
  end = TICK(end_frame);
  /* La boucle se voit quelques images après son vrai départ : on la remet sur la grille, pour qu'elle tourne rond dans un
   * séquenceur. Ou sur la barre de mesure, quand la musique y est déjà celle du tour suivant. */
  if (song->loop >= 0 && song->frames - song->loop > rate) {
    const int grid = (int)(sheet->finest * kTick), seen = TICK(song->loop), after = end, late = seen % grid;
    const int turn = (int)floor((after - seen) / (double)grid + 0.5) * grid;
    looped = seen;
    if (turn > 0 && abs(after - seen - turn) <= TICK(song->loop + 3) - seen) {
      if (late <= TICK(song->loop + 6) - seen)
        looped -= late;
      else if (grid - late <= TICK(song->loop + 2) - seen)
        looped += grid - late;
      for (i = SHEET_measure_count(sheet) - 1; i > 0 && bar(sheet, i, shift) > looped; i--)
        ;
      if (i >= 0 && bar(sheet, i, shift) < looped && same_music(song, sheet, shift, bar(sheet, i, shift), looped, turn))
        looped = bar(sheet, i, shift);
      end = looped + turn;
    }
  }

  put_number(&b, 0x4D546864, 4); /* MThd */
  put_number(&b, 6, 4);
  put_number(&b, 1, 2);
  struck = malloc((song->note_count + 1) * sizeof(HIT));
  if (struck == NULL)
    return NULL;
  for (v = 0; v < song->voice_count; v++) {
    const TRACK_VOICE *voice = &song->voices[v];
    tracks += !only_hits(song, voice);
    for (i = 0; i < voice->count; i++) {
      const TRACK_NOTE *note = &song->notes[voice->first + i];
      const int from = TICK(note->frame);
      if (note->frame >= end_frame || from >= end)
        break;
      if (note->volume && SHEET_hit(note, voice->chip))
        struck[struck_count++] = (HIT){from, TICK(note->frame + note->held), SHEET_hit(note, voice->chip), velocity_of(note, voice->chip)};
    }
  }
  put_number(&b, tracks + (struck_count > 0), 2);
  put_number(&b, TICKS, 2);

  /* 1. La piste du chef d'orchestre : le titre, la mesure, l'armure et le tempo */
  add_meta(&t, 0, 3, title, (int)strlen(title));
  data[0] = sheet->top, data[1] = sheet->bottom == 8 ? 3 : 2, data[2] = sheet->beat == 72 ? 36 : 24, data[3] = 8;
  add_meta(&t, 0, 0x58, data, 4);
  data[0] = (uint8_t)sheet->fifths, data[1] = 0;
  add_meta(&t, 0, 0x59, data, 2);
  /* Mesure après mesure, le tempo ne change que si la musique s'en écarte pour de bon */
  measures = SHEET_measure_count(sheet);
  for (i = 0; i < measures; i++) {
    const int from = SHEET_measure(sheet, i), to = SHEET_measure(sheet, i + 1);
    const double first = SHEET_frame(sheet, from), seconds = (SHEET_frame(sheet, to) - first) / rate;
    const int at = (int)floor((from + shift) * kTick + 0.5);
    double planned;
    if (at >= end)
      break;
    planned = tempo / 1e6 * (to - from) / QUARTER;
    if (tempo == 0 || fabs(drift + planned - seconds) > 0.035) {
      tempo = (int)fmin(fmax((seconds - drift) * 1e6 * QUARTER / (to - from), 60000), 16000000);
      data[0] = tempo >> 16, data[1] = tempo >> 8 & 0xFF, data[2] = tempo & 0xFF;
      add_meta(&t, i ? at : 0, 0x51, data, 3);
      planned = tempo / 1e6 * (to - from) / QUARTER;
    }
    drift += planned - seconds;
  }
  if (looped >= 0) {
    add_meta(&t, looped, 6, "loopStart", 9);
    add_meta(&t, end, 6, "loopEnd", 7);
  }
  put_track(&b, &t, end);

  /* 2. Une piste par voix */
  for (v = 0; v < song->voice_count; v++) {
    const TRACK_VOICE *voice = &song->voices[v];
    const int drums = voice->chip == TRACK_DRUMS;
    int mine = 9, program = -1;
    if (only_hits(song, voice))
      continue;
    if (!drums) {
      if (channel % 16 == 9)
        channel++; /* le canal 10 est celui de la batterie */
      mine = channel % 16;
    }
    snprintf(name, sizeof(name), drums ? "%s" : "%s%d", voice_name(voice->chip), voice->number - 1);
    add_meta(&t, 0, 3, name, (int)strlen(name));
    if (!drums && channel >= 16) { /* au-delà de seize canaux, un autre port */
      data[0] = channel / 16;
      add_meta(&t, 0, 0x21, data, 1);
    }
    for (i = 0; i < voice->count; i++) {
      const TRACK_NOTE *note = &song->notes[voice->first + i];
      const int from = TICK(note->frame), velocity = velocity_of(note, voice->chip);
      int to = TICK(note->frame + note->held), h;
      if (note->frame >= end_frame || from >= end)
        break;
      if (note->note == -1 || note->volume == 0 || SHEET_hit(note, voice->chip))
        continue;
      if (to > end)
        to = end;
      if (to <= from)
        to = from + 1;
      if (drums) {
        for (h = 0; h < 5; h++)
          if (note->note >> h & 1) {
            add_message(&t, from, RANK_ON, 0x99, hits[h], velocity);
            add_message(&t, to < from + TICKS / 4 ? to : from + TICKS / 4, RANK_OFF, 0x89, hits[h], 0);
          }
      } else {
        const int wanted = program_of(note, voice->chip);
        if (wanted != program) {
          add_message(&t, program < 0 ? 0 : from, RANK_SET, 0xC0 | mine, wanted - 1, 0);
          program = wanted;
        }
        add_message(&t, from, RANK_ON, 0x90 | mine, note->note, velocity);
        add_message(&t, to, RANK_OFF, 0x80 | mine, note->note, 0);
      }
    }
    if (!drums)
      channel++;
    put_track(&b, &t, end);
  }
#undef TICK

  /* 3. Les percussions glissées entre les notes, toutes voix réunies */
  if (struck_count) {
    qsort(struck, struck_count, sizeof(HIT), by_moment);
    add_meta(&t, 0, 3, "PERC", 4);
    for (i = 0; i < struck_count; i++) {
      int to = struck[i].to < end ? struck[i].to : end, j;
      if (i && struck[i - 1].from == struck[i].from && struck[i - 1].hit == struck[i].hit)
        continue; /* deux voix ensemble : la plus forte */
      for (j = i + 1; j < struck_count && struck[j].from < to; j++)
        if (struck[j].hit == struck[i].hit && struck[j].from > struck[i].from)
          to = struck[j].from;
      if (to <= struck[i].from)
        to = struck[i].from + 1;
      add_message(&t, struck[i].from, RANK_ON, 0x99, struck[i].hit, struck[i].velocity);
      add_message(&t, to, RANK_OFF, 0x89, struck[i].hit, 0);
    }
    put_track(&b, &t, end);
  }
  free(struck);
  if (b.failed) {
    free(b.data);
    return NULL;
  }
  *size = b.count;
  return b.data;
}
