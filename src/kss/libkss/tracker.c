/* tracker.c : voir tracker.h.
 *
 * 1. Un petit Z80 fait tourner INIT, puis PLAY image par image. Chaque octet, en mémoire et dans les registres, porte la
 *    liste des endroits du fichier dont il dépend (SOURCES), avec l'adresse de l'instruction qui les a lus.
 * 2. À chaque image, on note de quoi dépend la hauteur de chaque voie : l'octet de la partition, mais aussi la table des
 *    notes, l'enveloppe, le vibrato...
 * 3. Reste à reconnaître la partition dans le lot. L'instruction qui lit les notes est la même pour tout le jeu, et elle
 *    avance pas à pas dans beaucoup d'octets différents. Une table, elle, est relue sans arrêt et dans le désordre. */
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include "tracker.h"
#include "kssroute.h"

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;

/* ---------------------------------------------------------------- les étiquettes */

enum { KEEP = 12, SAME = 2, DEEP = 5, NEAR = 24, VOICES = 69, PAGES = 0x201 };

/* Où : adresse vue du Z80, avec (banque + 1) << 16, ou RAM_PAGE << 16 pour ce que le programme a préparé en mémoire */
#define RAM_PAGE 0x200
typedef struct { u32 where, turn; u16 reader; } SOURCE; /* turn : le numéro de la lecture */

/* depth : 0, la valeur elle-même ; 1, elle a servi d'adresse pour la trouver ; et ainsi de suite */
typedef struct { u8 count, depth[KEEP]; SOURCE from[KEEP]; } SOURCES;

typedef struct { u8 v; u32 copy; SOURCES s; } BYTE8; /* copy : c'est la copie exacte de cet octet du fichier. 0 : non */
typedef struct { BYTE8 b; int written; } CELL;       /* written : à quelle image */
typedef struct { SOURCES s; u8 v; } CHIPREG;

typedef struct {
  int frame;
  float pitch; /* numéro MIDI, 0 : aucune */
  short voice;
  u8 on, extra, count;
  u32 first; /* dans MARKS.points */
} MARK;

typedef struct { u32 where, turn, low; u16 reader; u8 depth, size; } POINT;

typedef struct { MARK *marks; POINT *points; u32 count, room, point_count, point_room; int failed; } MARKS;

typedef struct Z {
  CELL ram[0x10000];
  u8 image[0x10000];
  const u8 *bank[256];
  u8 *cut; /* la banque coupée par la fin du fichier, complétée par des zéros. Puis une vide, pour celles qui manquent */
  int bank8k, page[2], ram_mode, sega, no_scc;
  int frame;
  u32 turn;
  u64 state; /* résumé de la mémoire : le revoir, c'est être revenu au même point du morceau */
  BYTE8 r[8], alt[8], ix[2], iy[2];
  u16 pc, sp, at;
  u8 f, f2;
  u32 steps;
  CHIPREG psg[16], sn[8], scc[256], opll[256], opl[256], moon[512], wave[256];
  u8 psg_at, sn_at, opll_at, opl_at, wave_at;
  u16 moon_at;
  int *seen[PAGES]; /* à quelle image chaque octet a été lu, plus un */
  SOURCES last[VOICES];
  int last_on[VOICES];
  MARKS *out;
  u8 hits; /* les derniers tambours frappés de l'OPLL. Des programmes ne relâchent pas les autres, qui se taisent pourtant */
  u8 struck[VOICES]; /* pendant cette image, la touche a été enfoncée. Même relâchée juste avant, dans la même image */
  float *heights; /* la hauteur jouée par le PSG et la SCC, VoiceOPLL par image : là, tout compte, même un simple glissement */
  u8 *volumes; /* VOICES par image, de 0 à 15. Avec STRUCK si la touche a été enfoncée */
  u8 *tones;   /* l'instrument des neuf voies de l'OPLL, image par image */
  struct LOG { u32 where; u16 reader; } *log; /* toutes les lectures, dans l'ordre */
  u32 log_count, log_room, *log_at;           /* log_at : où commence chaque image */
} Z;

enum { B, C, D, E, H, L, M, A };
enum { FC = 1, FN = 2, FP = 4, FH = 16, FZ = 64, FS = 128 };

static void add(SOURCES *to, SOURCE s, int depth) {
  int i, worst = 0, same = 0, oldest = 0;
  if (depth > DEEP)
    return;
  for (i = 0; i < to->count; i++)
    if (to->from[i].where == s.where) {
      if (depth < to->depth[i] || (depth == to->depth[i] && s.turn > to->from[i].turn)) {
        to->depth[i] = depth;
        to->from[i] = s;
      }
      return;
    }
  /* Un vibrato ajoute sans fin les octets de sa table : la même instruction ne garde que ses dernières lectures */
  for (i = 0; i < to->count; i++)
    if (to->from[i].reader == s.reader && to->depth[i] == depth && (same++ == 0 || to->from[i].turn < to->from[oldest].turn))
      oldest = i;
  if (same >= SAME) {
    if (to->from[oldest].turn < s.turn)
      to->from[oldest] = s;
    return;
  }
  if (to->count < KEEP) {
    to->from[to->count] = s;
    to->depth[to->count++] = depth;
    return;
  }
  /* Plein : le plus lointain, puis le plus ancien, cède sa place */
  for (i = 1; i < KEEP; i++)
    if (to->depth[i] > to->depth[worst] || (to->depth[i] == to->depth[worst] && to->from[i].turn < to->from[worst].turn))
      worst = i;
  if (to->depth[worst] > depth || (to->depth[worst] == depth && to->from[worst].turn < s.turn)) {
    to->depth[worst] = depth;
    to->from[worst] = s;
  }
}

static void mix(SOURCES *to, const SOURCES *from, int deeper) {
  int i;
  for (i = 0; i < from->count; i++)
    add(to, from->from[i], from->depth[i] + deeper);
}

static const BYTE8 zero;
static const SOURCES none;

static BYTE8 plain(u8 v) {
  BYTE8 b = zero;
  b.v = v;
  return b;
}

static BYTE8 made(int v, const BYTE8 *x, const BYTE8 *y) {
  BYTE8 b = *x;
  b.v = (u8)v;
  b.copy = 0;
  if (y)
    mix(&b.s, &y->s, 0);
  return b;
}

/* ---------------------------------------------------------------- la mémoire */

static int in_bank(const Z *z, u16 a, u8 *v, u32 *where) {
  int page;
  if (a < 0x8000 || a > 0xBFFF)
    return 0;
  page = z->page[z->bank8k && a >= 0xA000];
  if (page < 0)
    return 0;
  *v = z->bank[page] ? z->bank[page][a & (z->bank8k ? 0x1FFF : 0x3FFF)] : 0xFF;
  *where = (u32)(page + 1) << 16 | a;
  return 1;
}

static u8 peek(const Z *z, u16 a) {
  u8 v;
  u32 where;
  return in_bank(z, a, &v, &where) ? v : z->ram[a].b.v;
}

/* Un octet recopié avec ses voisins : c'est un morceau du fichier déplacé, pas une variable */
static int moved_block(const Z *z, u16 a) {
  u32 copy = z->ram[a].b.copy;
  int i, n = 1;
  if (!copy)
    return 0;
  for (i = 1; i < 8 && a >= i && z->ram[a - i].b.copy == copy - i; i++)
    n++;
  for (i = 1; i < 8 && a + i < 0x10000 && z->ram[a + i].b.copy == copy + i; i++)
    n++;
  return n >= 8;
}

static int grow(void **list, u32 *room, u32 need, size_t size);

static void saw(Z *z, u32 where) {
  int **page = &z->seen[where >> 16];
  if (*page == NULL)
    *page = calloc(0x10000, sizeof(int));
  if (*page)
    (*page)[where & 0xFFFF] = z->frame + 2;
  if (z->frame >= 0 && z->log_count < 8000000 && grow((void **)&z->log, &z->log_room, z->log_count + 1, sizeof(*z->log))) {
    z->log[z->log_count].where = where;
    z->log[z->log_count++].reader = z->at;
  }
}

static BYTE8 load(Z *z, u16 a, const SOURCES *address) {
  BYTE8 b;
  SOURCE s;
  u8 v;
  u32 where = 0;
  int prepared = 0;
  if (in_bank(z, a, &v, &where)) {
    b = zero;
    b.v = v;
  } else {
    const CELL *cell = &z->ram[a];
    b = cell->b;
    if (moved_block(z, a))
      where = b.copy;
    else if (cell->written == -1 && z->frame >= 0) { /* calculé par INIT, et plus touché depuis */
      where = (u32)RAM_PAGE << 16 | a;
      prepared = 1;
    } else
      return b; /* une variable du programme : elle garde ses étiquettes */
  }
  if (!prepared) {
    b.s.count = 0;
    b.copy = where;
  } else
    b.copy = 0;
  saw(z, where);
  s.where = where;
  s.turn = ++z->turn;
  s.reader = z->at;
  add(&b.s, s, 0);
  if (address)
    mix(&b.s, address, 1);
  return b;
}

static u64 trace(u32 a, u8 v) {
  u64 h = ((u64)a << 8 | v) * 0x9E3779B97F4A7C15ull;
  h ^= h >> 29;
  h *= 0xBF58476D1CE4E5B9ull;
  return h ^ h >> 32;
}

static void put(Z *z, u16 a, BYTE8 b) {
  if (z->bank8k && (a == 0x9000 || a == 0xB000) && z->bank[b.v])
    z->page[a == 0xB000] = b.v;
  if (!z->no_scc && ((a & 0xFF00) == 0x9800 || (a & 0xFF00) == 0xB800)) {
    int x = a & 0xFF, plus = a >> 8 == 0xB8;
    if (plus)
      x = x >= 0xA0 && x < 0xC0 ? x - 0x20 : x >= 0x80 && x < 0xA0 ? 0 : x; /* SCC+ : les hauteurs sont plus loin */
    else if (x >= 0x90 && x < 0xA0)
      x -= 0x10;
    if (x >= 0x80) {
      z->scc[x].v = b.v;
      z->scc[x].s = b.s;
    }
  }
  if (a >= 0x8000 && a < 0xC000 && (!z->ram_mode || z->page[z->bank8k && a >= 0xA000] >= 0))
    return;
  z->state ^= trace(a, z->ram[a].b.v) ^ trace(a, b.v);
  z->ram[a].b = b;
  z->ram[a].written = z->frame;
}

enum { VoicePSG = 0, VoiceSCC = 3, VoiceOPLL = 8, VoiceDrums = 17, VoiceOPL = 18, VoiceMoon = 27, VoiceWave = 45 };
enum { STRUCK = 0x80 };

/* Un registre de touche : bit, celui qui l'enfonce */
static void key(Z *z, int voice, u8 before, u8 now, int bit) {
  if (now & bit && !(before & bit))
    z->struck[voice] = 1;
}

static void set_chip(CHIPREG *reg, const BYTE8 *b) {
  reg->v = b->v;
  reg->s = b->s;
}

static void output(Z *z, u8 port, BYTE8 b) {
  switch (port) {
  case 0xA0: z->psg_at = b.v & 15; break;
  case 0xA1: set_chip(&z->psg[z->psg_at], &b); break;
  case 0x7C: case 0xF0: z->opll_at = b.v; break;
  case 0x7D: case 0xF1:
    if (z->opll_at >= 0x20 && z->opll_at <= 0x28)
      key(z, VoiceOPLL + z->opll_at - 0x20, z->opll[z->opll_at].v, b.v, 0x10);
    if (z->opll_at == 0x0E && b.v & 0x20) {
      const u8 fresh = b.v & 0x1F & ~(z->opll[0x0E].v & 0x20 ? z->opll[0x0E].v : 0);
      if (fresh) {
        z->hits = z->struck[VoiceDrums] ? z->hits | fresh : fresh;
        z->struck[VoiceDrums] = 1;
      }
    }
    set_chip(&z->opll[z->opll_at], &b);
    break;
  case 0xC0: z->opl_at = b.v; break;
  case 0xC1:
    if (z->opl_at >= 0xB0 && z->opl_at <= 0xB8)
      key(z, VoiceOPL + z->opl_at - 0xB0, z->opl[z->opl_at].v, b.v, 0x20);
    set_chip(&z->opl[z->opl_at], &b);
    break;
  case 0xC4: z->moon_at = b.v; break;
  case 0xC6: z->moon_at = 0x100 | b.v; break;
  case 0xC5: case 0xC7:
    if ((z->moon_at & 0xFF) >= 0xB0 && (z->moon_at & 0xFF) <= 0xB8)
      key(z, VoiceMoon + (z->moon_at & 0xFF) - 0xB0 + (z->moon_at >> 8) * 9, z->moon[z->moon_at].v, b.v, 0x20);
    set_chip(&z->moon[z->moon_at], &b);
    break;
  case 0x7E: case 0x7F:
    if (!z->sega) {
      if (port == 0x7E) z->wave_at = b.v;
      else if (z->wave_at != 6) {
        if (z->wave_at >= 0x68 && z->wave_at < 0x80)
          key(z, VoiceWave + z->wave_at - 0x68, z->wave[z->wave_at].v, b.v, 0x80);
        set_chip(&z->wave[z->wave_at], &b);
      }
    } else if (b.v & 0x80) { /* SN76489 : registres 0, 2, 4 la hauteur ; 1, 3, 5 le volume */
      z->sn_at = b.v >> 4 & 7;
      set_chip(&z->sn[z->sn_at], &b);
    } else if (!(z->sn_at & 1) && z->sn_at < 6)
      set_chip(&z->psg[8 + z->sn_at / 2], &b); /* le haut de la hauteur */
    else
      set_chip(&z->sn[z->sn_at], &b);
    break;
  case 0xFE:
    if (!z->bank8k) z->page[0] = z->bank[b.v] ? b.v : -1;
    break;
  }
}

static BYTE8 input(Z *z, u8 port) {
  BYTE8 b = plain(0xFF);
  if (port == 0xA2) {
    b.v = z->psg[z->psg_at].v;
    b.s = z->psg[z->psg_at].s;
  } else if (port == 0xC4 || port == 0xC6 || (port == 0x7F && !z->sega))
    b.v = port == 0x7F ? z->wave[z->wave_at].v : 0; /* la MoonSound est toujours prête */
  return b;
}

/* ---------------------------------------------------------------- le Z80 */

#define W(p) ((p)[0].v << 8 | (p)[1].v)

static u8 parity(u8 v) {
  v ^= v >> 4;
  v ^= v >> 2;
  v ^= v >> 1;
  return v & 1 ? 0 : FP;
}

static u8 sz(int v) { return (v & 0xA8) | (v & 0xFF ? 0 : FZ); }

static u8 fetch(Z *z) { return peek(z, z->pc++); }

/* Un octet qui suit l'instruction. Certains programmes l'écrivent eux-mêmes : c'est alors une variable comme une autre */
static BYTE8 operand(Z *z) {
  const u16 a = z->pc++;
  u8 v;
  u32 where;
  if (in_bank(z, a, &v, &where))
    return plain(v);
  if (z->ram[a].written >= 0 && !moved_block(z, a))
    return z->ram[a].b;
  return plain(z->ram[a].b.v);
}

static u16 word(Z *z) {
  u16 v = fetch(z);
  return v | fetch(z) << 8;
}

static SOURCES both(const BYTE8 *p) {
  SOURCES s = p[1].s;
  mix(&s, &p[0].s, 0);
  return s;
}

/* s : NULL, les étiquettes restent celles d'avant */
static void set_pair(BYTE8 *p, int v, const SOURCES *s) {
  p[0].v = v >> 8;
  p[1].v = v;
  p[0].copy = p[1].copy = 0;
  if (s)
    p[0].s = p[1].s = *s;
}

static void push(Z *z, BYTE8 high, BYTE8 low) {
  put(z, --z->sp, high);
  put(z, --z->sp, low);
}

static void push_pc(Z *z) { push(z, plain(z->pc >> 8), plain(z->pc)); }

static BYTE8 pop(Z *z) { return z->ram[z->sp++].b; }

static u16 pop_pc(Z *z) {
  u16 v = pop(z).v;
  return v | pop(z).v << 8;
}

static void compute(Z *z, int op, BYTE8 b) {
  BYTE8 *a = &z->r[A];
  int x = a->v, y = b.v, c = z->f & 1, q;
  switch (op) {
  case 0: c = 0; /* add */
  case 1:
    q = x + y + c;
    z->f = sz(q) | (q >> 8 & 1) | ((x ^ y ^ q) & FH) | (((x ^ q) & (y ^ q) & 0x80) >> 5);
    *a = made(q, a, &b);
    break;
  case 2: c = 0; /* sub */
  case 3:
    q = x - y - c;
    z->f = sz(q) | (q >> 8 & 1) | FN | ((x ^ y ^ q) & FH) | (((x ^ y) & (x ^ q) & 0x80) >> 5);
    *a = made(q, a, &b);
    break;
  case 4:
    q = x & y;
    z->f = sz(q) | FH | parity(q);
    *a = made(q, a, &b);
    break;
  case 5:
    q = x ^ y;
    z->f = sz(q) | parity(q);
    *a = made(q, a, &b);
    break;
  case 6:
    q = x | y;
    z->f = sz(q) | parity(q);
    *a = made(q, a, &b);
    break;
  case 7:
    q = x - y;
    z->f = (sz(q) & ~0x28) | (y & 0x28) | (q >> 8 & 1) | FN | ((x ^ y ^ q) & FH) | (((x ^ y) & (x ^ q) & 0x80) >> 5);
    break;
  }
}

static BYTE8 rotate(Z *z, int op, BYTE8 b) {
  int x = b.v, c = z->f & 1, out = op & 1 ? x & 1 : x >> 7, q;
  switch (op) {
  case 0: q = x << 1 | out; break;
  case 1: q = x >> 1 | out << 7; break;
  case 2: q = x << 1 | c; break;
  case 3: q = x >> 1 | c << 7; break;
  case 4: q = x << 1; break;
  case 5: q = x >> 1 | (x & 0x80); break;
  case 6: q = x << 1 | 1; break;
  default: q = x >> 1; break;
  }
  b.v = q;
  b.copy = 0;
  z->f = sz(b.v) | parity(b.v) | out;
  return b;
}

static int test(const Z *z, int cond) {
  static const u8 flags[4] = {FZ, FC, FP, FS};
  int set = (z->f & flags[cond >> 1]) != 0;
  return cond & 1 ? set : !set;
}

/* La paire numéro p. h : HL, ou IX ou IY à sa place */
static void get_pair(Z *z, const BYTE8 *h, int p, BYTE8 out[2]) {
  if (p == 3) {
    out[0] = plain(z->sp >> 8);
    out[1] = plain(z->sp);
  } else {
    const BYTE8 *from = p == 2 ? h : &z->r[p * 2];
    out[0] = from[0];
    out[1] = from[1];
  }
}

static void block(Z *z, int y, int op) {
  BYTE8 *r = z->r, b;
  const int step = y & 1 ? -1 : 1, again = y >= 6;
  const u16 hl = W(&r[H]), de = W(&r[D]);
  const SOURCES from = both(&r[H]);
  u16 bc = W(&r[B]);
  int q, more;
  if (op < 2) { /* ldi, cpi... */
    b = load(z, hl, &from);
    set_pair(&r[H], hl + step, NULL);
    set_pair(&r[B], --bc, NULL);
    if (op == 0) {
      put(z, de, b);
      set_pair(&r[D], de + step, NULL);
      z->f = (z->f & 0xC1) | (bc ? FP : 0);
      more = bc != 0;
    } else {
      q = r[A].v - b.v;
      z->f = (z->f & 1) | FN | (sz(q) & 0xC0) | ((r[A].v ^ b.v ^ q) & FH) | (bc ? FP : 0);
      more = bc && (q & 0xFF);
    }
  } else { /* ini, outi... */
    if (op == 2) {
      put(z, hl, input(z, r[C].v));
      r[B].v--;
    } else {
      b = load(z, hl, &from);
      r[B].v--;
      output(z, r[C].v, b);
    }
    set_pair(&r[H], hl + step, NULL);
    z->f = (z->f & 1) | FN | sz(r[B].v);
    more = r[B].v != 0;
  }
  if (again && more)
    z->pc -= 2;
}

static void step_ed(Z *z) {
  BYTE8 *r = z->r, *h = &r[H], s[2], b;
  const u8 op = fetch(z);
  const int x = op >> 6, y = op >> 3 & 7, k = op & 7, p = y >> 1, q = y & 1;
  if (x == 2 && k < 4 && y >= 4) {
    block(z, y, k);
    return;
  }
  if (x != 1)
    return;
  switch (k) {
  case 0:
    b = input(z, r[C].v);
    z->f = (z->f & 1) | sz(b.v) | parity(b.v);
    if (y != 6) r[y] = b;
    break;
  case 1: output(z, r[C].v, y == 6 ? zero : r[y]); break;
  case 2: {
    int m, n, c = z->f & 1, v;
    SOURCES from = both(h), other;
    get_pair(z, h, p, s);
    m = W(h);
    n = W(s);
    v = q ? m + n + c : m - n - c;
    other = both(s);
    mix(&from, &other, 0);
    z->f = (v >> 8 & 0xA8) | (v & 0xFFFF ? 0 : FZ) | (v >> 16 & 1) | ((m ^ n ^ v) >> 8 & FH) | (q ? 0 : FN) |
           ((q ? (m ^ v) & (n ^ v) : (m ^ n) & (m ^ v)) & 0x8000) >> 13;
    set_pair(h, v, &from);
    break;
  }
  case 3: {
    BYTE8 low = operand(z), high = operand(z);
    const u16 a = low.v | high.v << 8;
    if (!q) {
      get_pair(z, h, p, s);
      put(z, a, s[1]);
      put(z, a + 1, s[0]);
    } else {
      low = load(z, a, &low.s);
      high = load(z, a + 1, &high.s);
      if (p == 3) z->sp = low.v | high.v << 8;
      else {
        r[p * 2] = high;
        r[p * 2 + 1] = low;
      }
    }
    break;
  }
  case 4:
    b = r[A];
    r[A].v = 0;
    compute(z, 2, b);
    r[A].s = b.s;
    break;
  case 5: z->pc = pop_pc(z); break;
  case 7:
    if (y == 2 || y == 3) { /* ld a,i ; ld a,r */
      r[A] = plain(z->steps * 7 & 127);
      z->f = (z->f & 1) | sz(r[A].v);
    } else if (y == 4 || y == 5) { /* rrd, rld */
      const SOURCES from = both(h);
      const BYTE8 m = load(z, W(h), &from), a = r[A];
      put(z, W(h), made(y == 4 ? m.v >> 4 | a.v << 4 : m.v << 4 | (a.v & 15), &m, &a));
      r[A] = made((a.v & 0xF0) | (y == 4 ? m.v & 15 : m.v >> 4), &a, &m);
      z->f = (z->f & 1) | sz(r[A].v) | parity(r[A].v);
    }
    break;
  }
}

static void step(Z *z) {
  BYTE8 *r = z->r, *h = &r[H], b, s[2];
  SOURCES from;
  int index = 0, x, y, k, p, q;
  u16 a;
  u8 op;

  z->steps++;
  z->at = z->pc;
  op = fetch(z);
  while (op == 0xDD || op == 0xFD) {
    h = op == 0xDD ? z->ix : z->iy;
    index = 1;
    op = fetch(z);
  }

  /* (HL), ou (IX+d) : on ne garde pas les étiquettes d'IX, qui montre les variables d'une voie */
#define ADDRESS()                                                                                                      \
  do {                                                                                                                 \
    if (index) {                                                                                                       \
      a = W(h) + (int8_t)operand(z).v;                                                                                 \
      from = none;                                                                                                     \
    } else {                                                                                                           \
      a = W(h);                                                                                                        \
      from = both(h);                                                                                                  \
    }                                                                                                                  \
  } while (0)
#define REG(i) ((i) == 4 ? &h[0] : (i) == 5 ? &h[1] : &r[i])

  if (op == 0xCB) {
    int memory;
    ADDRESS();
    op = fetch(z);
    x = op >> 6, y = op >> 3 & 7, k = op & 7;
    memory = k == 6 || index;
    b = memory ? load(z, a, &from) : r[k];
    if (x == 1) {
      q = b.v & 1 << y;
      z->f = (z->f & 1) | FH | (q ? q & 0x80 : FZ | FP) | (b.v & 0x28);
      return;
    }
    if (x == 0) b = rotate(z, y, b);
    else {
      b.v = x == 2 ? b.v & ~(1 << y) : b.v | 1 << y;
      b.copy = 0;
    }
    if (memory) put(z, a, b);
    if (k != 6) r[k] = b;
    return;
  }
  if (op == 0xED) {
    step_ed(z);
    return;
  }

  x = op >> 6, y = op >> 3 & 7, k = op & 7, p = y >> 1, q = y & 1;
  if (x == 1) {
    if (op == 0x76) return; /* halt */
    if (k == 6) {
      ADDRESS();
      r[y] = load(z, a, &from);
    } else if (y == 6) {
      ADDRESS();
      put(z, a, r[k]);
    } else *REG(y) = *REG(k);
    return;
  }
  if (x == 2) {
    if (k == 6) {
      ADDRESS();
      compute(z, y, load(z, a, &from));
    } else {
      compute(z, y, *REG(k));
      if (k == A && (y == 5 || y == 2)) r[A] = zero; /* xor a, sub a : zéro, et rien d'autre */
    }
    return;
  }
  if (x == 0) switch (k) {
  case 0:
    if (y == 0) return;
    if (y == 1) {
      const u8 f = z->f;
      b = r[A], r[A] = z->alt[A], z->alt[A] = b;
      z->f = z->f2, z->f2 = f;
      return;
    }
    a = fetch(z);
    if (y == 2) r[B].copy = 0;
    if (y == 2 ? --r[B].v != 0 : y == 3 || test(z, y - 4)) z->pc += (int8_t)a;
    return;
  case 1:
    if (!q) {
      s[1] = operand(z);
      s[0] = operand(z);
      if (p == 3) z->sp = W(s);
      else {
        REG(p * 2)[0] = s[0];
        *REG(p * 2 + 1) = s[1];
      }
    } else {
      int m = W(h), n, v;
      SOURCES other;
      get_pair(z, h, p, s);
      n = W(s), v = m + n;
      from = both(h);
      other = both(s);
      mix(&from, &other, 0);
      z->f = (z->f & 0xC4) | (v >> 16 & 1) | (v >> 8 & 0x28) | ((m ^ n ^ v) >> 8 & FH);
      set_pair(h, v, &from);
    }
    return;
  case 2:
    if (p < 2) {
      from = both(&r[p * 2]);
      a = W(&r[p * 2]);
      if (q) r[A] = load(z, a, &from);
      else put(z, a, r[A]);
    } else {
      s[1] = operand(z);
      s[0] = operand(z);
      a = W(s);
      from = both(s);
      if (p == 3 && q) r[A] = load(z, a, &from);
      else if (p == 3) put(z, a, r[A]);
      else if (q) {
        h[1] = load(z, a, &from);
        h[0] = load(z, a + 1, &from);
      } else {
        put(z, a, h[1]);
        put(z, a + 1, h[0]);
      }
    }
    return;
  case 3:
    if (p == 3) z->sp += q ? -1 : 1;
    else set_pair(p == 2 ? h : &r[p * 2], W(p == 2 ? h : &r[p * 2]) + (q ? -1 : 1), NULL);
    return;
  case 4: case 5: {
    int old, v;
    if (y == 6) {
      ADDRESS();
      b = load(z, a, &from);
    } else b = *REG(y);
    old = b.v;
    v = (k == 4 ? old + 1 : old - 1) & 0xFF;
    z->f = (z->f & 1) | sz(v) | (k == 4 ? ((v & 15) == 0 ? FH : 0) | (v == 0x80 ? FP : 0)
                                       : FN | ((old & 15) == 0 ? FH : 0) | (old == 0x80 ? FP : 0));
    b.v = v;
    b.copy = 0;
    if (y == 6) put(z, a, b);
    else *REG(y) = b;
    return;
  }
  case 6:
    if (y == 6) {
      ADDRESS();
      put(z, a, operand(z));
    } else *REG(y) = operand(z);
    return;
  case 7: {
    const u8 keep = z->f & 0xC4;
    if (y < 4) {
      r[A] = rotate(z, y, r[A]);
      z->f = keep | (z->f & 1) | (r[A].v & 0x28);
    } else if (y == 4) { /* daa */
      int v = r[A].v, c = z->f & 1, n = z->f & FN, fix = 0, w;
      if ((z->f & FH) || (v & 15) > 9) fix = 6;
      if (c || v > 0x99) fix |= 0x60, c = 1;
      w = n ? v - fix : v + fix;
      z->f = sz(w) | parity(w) | c | n | ((v ^ w) & FH);
      r[A].v = w;
      r[A].copy = 0;
    } else if (y == 5) {
      r[A].v ^= 0xFF;
      r[A].copy = 0;
      z->f |= FH | FN;
    } else z->f = keep | (y == 6 || !(z->f & 1) ? 1 : FH);
    return;
  }
  }

  switch (k) {
  case 0:
    if (test(z, y)) z->pc = pop_pc(z);
    break;
  case 1:
    if (!q) {
      s[1] = pop(z);
      s[0] = pop(z);
      if (p == 3) {
        r[A] = s[0];
        z->f = s[1].v;
      } else {
        BYTE8 *to = p == 2 ? h : &r[p * 2];
        to[0] = s[0], to[1] = s[1];
      }
    } else if (p == 0) z->pc = pop_pc(z);
    else if (p == 1) {
      int i;
      for (i = 0; i < 6; i++) b = r[i], r[i] = z->alt[i], z->alt[i] = b;
    } else if (p == 2) z->pc = W(h);
    else z->sp = W(h);
    break;
  case 2:
    a = word(z);
    if (test(z, y)) z->pc = a;
    break;
  case 3:
    if (y == 0) z->pc = word(z);
    else if (y == 2) output(z, fetch(z), r[A]);
    else if (y == 3) r[A] = input(z, fetch(z));
    else if (y == 4) { /* ex (sp),hl */
      s[1] = z->ram[z->sp].b;
      s[0] = z->ram[(u16)(z->sp + 1)].b;
      put(z, z->sp, h[1]);
      put(z, z->sp + 1, h[0]);
      h[0] = s[0], h[1] = s[1];
    } else if (y == 5) {
      b = r[D], r[D] = r[H], r[H] = b;
      b = r[E], r[E] = r[L], r[L] = b;
    }
    break;
  case 4:
    a = word(z);
    if (test(z, y)) {
      push_pc(z);
      z->pc = a;
    }
    break;
  case 5:
    if (!q) {
      if (p == 3) push(z, r[A], plain(z->f));
      else push(z, p == 2 ? h[0] : r[p * 2], p == 2 ? h[1] : r[p * 2 + 1]);
    } else if (p == 0) {
      a = word(z);
      push_pc(z);
      z->pc = a;
    }
    break;
  case 6: compute(z, y, operand(z)); break;
  case 7:
    push_pc(z);
    z->pc = y * 8;
    break;
  }
}

enum { STOP_AT = 0xF37C };

/* 0 : la routine n'est pas revenue */
static int run(Z *z, u16 routine, long most) {
  z->sp = STOP_AT;
  z->pc = STOP_AT;
  push_pc(z);
  z->pc = routine;
  while (most-- > 0) {
    if (z->pc == STOP_AT)
      return 1;
    step(z);
  }
  return 0;
}

/* ---------------------------------------------------------------- ce que les puces reçoivent */

static int grow(void **list, u32 *room, u32 need, size_t size) {
  void *more;
  u32 want = *room ? *room * 2 : 4096;
  if (need <= *room)
    return 1;
  while (want < need)
    want *= 2;
  more = realloc(*list, want * size);
  if (more == NULL)
    return 0;
  *list = more;
  *room = want;
  return 1;
}

/* Les octets lus à la même image, juste autour de celui-là : la commande entière */
static void around(const Z *z, u32 where, u32 *low, u8 *size) {
  const int *page = z->seen[where >> 16];
  const int a = where & 0xFFFF;
  int from = a, to = a;
  *low = where;
  *size = 1;
  if (page == NULL || page[a] == 0)
    return;
  while (from > 0 && page[from - 1] == page[a] && a - from < TRACK_BYTES - 1)
    from--;
  while (to < 0xFFFF && page[to + 1] == page[a] && to - from < TRACK_BYTES - 1)
    to++;
  *low = (where & ~0xFFFFu) | from;
  *size = to - from + 1;
}

static void look(Z *z, int voice, double hz, int on, int extra, const CHIPREG *one, const CHIPREG *two) {
  MARKS *out = z->out;
  SOURCES s = one->s;
  MARK *mark;
  int i, same;
  if (two)
    mix(&s, &two->s, 0);
  same = s.count == z->last[voice].count && on == z->last_on[voice];
  for (i = 0; same && i < s.count; i++)
    same = s.from[i].where == z->last[voice].from[i].where && s.from[i].turn == z->last[voice].from[i].turn;
  if (same)
    return;
  z->last[voice] = s;
  z->last_on[voice] = on;
  if (!grow((void **)&out->marks, &out->room, out->count + 1, sizeof(MARK)) ||
      !grow((void **)&out->points, &out->point_room, out->point_count + KEEP, sizeof(POINT))) {
    out->failed = 1;
    return;
  }
  mark = &out->marks[out->count++];
  mark->frame = z->frame;
  mark->pitch = hz > 8 ? 69 + 12 * log2(hz / 440) : 0;
  mark->voice = voice;
  mark->on = on;
  mark->extra = extra;
  mark->count = s.count;
  mark->first = out->point_count;
  for (i = 0; i < s.count; i++) {
    POINT *point = &out->points[out->point_count++];
    point->where = s.from[i].where;
    point->turn = s.from[i].turn;
    point->reader = s.from[i].reader;
    point->depth = s.depth[i];
    around(z, point->where, &point->low, &point->size);
  }
}

enum { NOISE = 1 };
/* Le volume de chaque voie, ramené à l'échelle du PSG : 15 est le plus fort. 16 : c'est l'enveloppe du PSG qui décide */
static void look_at_volumes(const Z *z, u8 *to) {
  static const u8 carrier[9] = {0x43, 0x44, 0x45, 0x4B, 0x4C, 0x4D, 0x53, 0x54, 0x55};
  const u8 bd = 15 - (z->opll[0x36].v & 15), hh = 15 - (z->opll[0x37].v >> 4), sd = 15 - (z->opll[0x37].v & 15);
  const u8 tom = 15 - (z->opll[0x38].v >> 4), cym = 15 - (z->opll[0x38].v & 15), drums[5] = {hh, cym, tom, sd, bd};
  int i;
  for (i = 0; i < 3; i++)
    to[VoicePSG + i] = z->sega ? 15 - (z->sn[i * 2 + 1].v & 15) : z->psg[8 + i].v & 16 ? 16 : z->psg[8 + i].v & 15;
  for (i = 0; i < 5; i++)
    to[VoiceSCC + i] = z->scc[0x8A + i].v & 15;
  for (i = 0; i < 9; i++) {
    to[VoiceOPLL + i] = 15 - (z->opll[0x30 + i].v & 15);
    to[VoiceOPL + i] = (63 - (z->opl[carrier[i]].v & 63)) * 15 / 63;
  }
  to[VoiceDrums] = 0;
  for (i = 0; i < 5; i++)
    if (z->hits >> i & 1 && drums[i] > to[VoiceDrums])
      to[VoiceDrums] = drums[i];
  for (i = 0; i < 18; i++)
    to[VoiceMoon + i] = (63 - (z->moon[carrier[i % 9] + (i >= 9 ? 0x100 : 0)].v & 63)) * 15 / 63;
  for (i = 0; i < 24; i++)
    to[VoiceWave + i] = (127 - (z->wave[0x50 + i].v >> 1)) * 15 / 127;
}

static void look_at_heights(const Z *z, float *to) {
  int i;
  for (i = 0; i < VoiceOPLL; i++) {
    const int k = i - VoiceSCC;
    const int p = k >= 0 ? (z->scc[0x80 + k * 2].v | (z->scc[0x81 + k * 2].v & 15) << 8) + 1 :
                  z->sega ? (z->sn[i * 2].v & 15) | (z->psg[8 + i].v & 63) << 4 : z->psg[i * 2].v | (z->psg[i * 2 + 1].v & 15) << 8;
    to[i] = p > 1 ? 69 + 12 * log2(111860.78 / p / 440) : 0;
  }
}

static void look_at_chips(Z *z) {
  const double tone = 111860.78, fm = 49716.0 / 0x80000;
  const int rhythm = z->opll[0x0E].v & 0x20;
  int i;
  for (i = 0; i < 3; i++) {
    if (z->sega) {
      const int p = (z->sn[i * 2].v & 15) | (z->psg[8 + i].v & 63) << 4;
      look(z, i, p ? tone / p : 0, (z->sn[i * 2 + 1].v & 15) != 15, 0, &z->sn[i * 2], &z->psg[8 + i]);
    } else {
      const int p = z->psg[i * 2].v | (z->psg[i * 2 + 1].v & 15) << 8, volume = z->psg[8 + i].v & 31;
      const int off = z->psg[7].v >> i, noise = !(off & 8), note = !(off & 1);
      look(z, i, p ? tone / p : 0, volume && (note || noise), noise && !note ? NOISE : 0, &z->psg[i * 2], &z->psg[i * 2 + 1]);
    }
  }
  for (i = 0; i < 5; i++) {
    const int p = z->scc[0x80 + i * 2].v | (z->scc[0x81 + i * 2].v & 15) << 8;
    look(z, VoiceSCC + i, p ? tone / (p + 1) : 0, (z->scc[0x8F].v >> i & 1) && (z->scc[0x8A + i].v & 15), 0,
         &z->scc[0x80 + i * 2], &z->scc[0x81 + i * 2]);
  }
  for (i = 0; i < 9; i++) {
    const int key = z->opll[0x20 + i].v;
    look(z, VoiceOPLL + i, (z->opll[0x10 + i].v | (key & 1) << 8) * (double)(1 << (key >> 1 & 7)) * fm,
         (key >> 4 & 1) && !(rhythm && i >= 6), 0, &z->opll[0x10 + i], &z->opll[0x20 + i]);
  }
  look(z, VoiceDrums, 0, rhythm ? z->opll[0x0E].v & 0x1F : 0, z->hits, &z->opll[0x0E], NULL);
  for (i = 0; i < 9; i++) {
    const int key = z->opl[0xB0 + i].v;
    look(z, VoiceOPL + i, (z->opl[0xA0 + i].v | (key & 3) << 8) * (double)(1 << (key >> 2 & 7)) * fm / 2, key >> 5 & 1, 0,
         &z->opl[0xA0 + i], &z->opl[0xB0 + i]);
  }
  if (z->sega)
    return;
  for (i = 0; i < 18; i++) {
    const int at = i % 9 + (i >= 9 ? 0x100 : 0), key = z->moon[0xB0 + at].v;
    look(z, VoiceMoon + i, (z->moon[0xA0 + at].v | (key & 3) << 8) * (double)(1 << (key >> 2 & 7)) * fm / 2, key >> 5 & 1, 0,
         &z->moon[0xA0 + at], &z->moon[0xB0 + at]);
  }
  for (i = 0; i < 24; i++) { /* les samples de la ROM ont une hauteur connue. Les autres sont notés comme s'ils étaient un do */
    const int low = z->wave[0x20 + i].v, high = z->wave[0x38 + i].v, oct = (high >> 4 ^ 8) - 8;
    const double own = ROUTE_note_of_tone((low & 1) << 8 | z->wave[0x08 + i].v), hz = 440 * pow(2, (own - 69) / 12) * (1024 + (low >> 1 | (high & 7) << 7)) / 1024 * pow(2, oct);
    look(z, VoiceWave + i, hz, z->wave[0x68 + i].v >> 7, 0, &z->wave[0x20 + i], &z->wave[0x38 + i]);
  }
}

/* ---------------------------------------------------------------- un morceau entier */

static Z *Z_new(const KSS *kss, int song) {
  static const u8 bios[] = {0xD3, 0xA0, 0xF5, 0x7B, 0xD3, 0xA1, 0xF1, 0xC9, 0xD3, 0xA0, 0xDB, 0xA2, 0xC9}; /* WRTPSG, RDPSG */
  static const u8 jumps[] = {0xC3, 0x01, 0x00, 0xC3, 0x09, 0x00};
  const u32 header = 16 + (kss->kssx ? kss->extra_size : 0), page = kss->bank_mode == KSS_8K ? 0x2000 : 0x4000;
  u32 i;
  Z *z;
  if (kss->type == VGMDATA || kss->data == NULL || kss->size <= header || (z = calloc(1, sizeof(Z))) == NULL)
    return NULL;
  memset(z->image, 0xC9, 0x4000);
  memcpy(z->image + 1, bios, sizeof(bios));
  memcpy(z->image + 0x93, jumps, sizeof(jumps));
  for (i = 0; i < 0x10000; i++)
    z->ram[i].written = -2;
  for (i = 0; i < kss->load_len && kss->load_adr + i < 0x10000 && header + i < kss->size; i++) {
    z->image[kss->load_adr + i] = kss->data[header + i];
    z->ram[kss->load_adr + i].b.copy = kss->load_adr + i;
  }
  for (i = 0; i < 0x10000; i++)
    z->ram[i].b.v = z->image[i];
  for (i = 0; i < kss->bank_num && kss->bank_offset + i < 256; i++) {
    const u32 at = header + kss->load_len + i * page;
    if (at + page <= kss->size) {
      z->bank[kss->bank_offset + i] = kss->data + at;
      continue;
    }
    /* Beaucoup de fichiers s'arrêtent avant la fin de leur dernière banque : le lecteur la complète, nous aussi */
    if (z->cut == NULL && (z->cut = calloc(2, 0x4000)) == NULL)
      break;
    if (at < kss->size)
      memcpy(z->cut, kss->data + at, kss->size - at);
    z->bank[kss->bank_offset + i] = z->cut + (at < kss->size ? 0 : 0x4000);
  }
  z->bank8k = kss->bank_mode == KSS_8K;
  z->page[0] = z->page[1] = -1;
  z->ram_mode = kss->ram_mode;
  z->sega = kss->sn76489 != 0;
  z->no_scc = z->sega || kss->type == MBMDATA || (kss->type == KSSDATA && !z->bank8k && kss->ram_mode); /* comme KSSPLAY_set_data */
  z->scc[0x8F].v = 0x1F; /* la SCC s'allume avec ses voix ouvertes, et des programmes comptent là-dessus */
  z->r[A].v = song;
  z->frame = -1;
  return z;
}

static void Z_delete(Z *z) {
  int i;
  if (z == NULL)
    return;
  for (i = 0; i < PAGES; i++)
    free(z->seen[i]);
  free(z->volumes);
  free(z->heights);
  free(z->tones);
  free(z->log);
  free(z->log_at);
  free(z->cut);
  free(z);
}

static u8 byte_at(const Z *z, u32 where) {
  const u32 page = where >> 16;
  if (page == RAM_PAGE)
    return z->ram[where & 0xFFFF].b.v;
  if (page == 0)
    return z->image[where];
  return z->bank[page - 1] ? z->bank[page - 1][where & (z->bank8k ? 0x1FFF : 0x3FFF)] : 0;
}

/* Rend la machine, pour y relire les octets. *loop : -1, ou l'image où le morceau reprend ; *frames : ce qui a été lu */
static Z *play(const KSS *kss, int song, int frames, MARKS *out, int *read, int *loop, const volatile int *stop) {
  Z *z = Z_new(kss, song);
  u64 *states;
  u32 *when, mask = 1, slot;
  int missed = 0, i;
  memset(out, 0, sizeof(*out));
  *read = 0;
  *loop = -1;
  if (z == NULL)
    return NULL;
  while (mask < (u32)frames * 2 + 16)
    mask *= 2;
  states = calloc(mask, sizeof(u64));
  when = calloc(mask--, sizeof(u32));
  z->out = out;
  run(z, kss->init_adr, 30000000);
  z->volumes = calloc((size_t)frames + 1, VOICES);
  z->heights = calloc((size_t)frames + 1, VoiceOPLL * sizeof(float));
  z->tones = calloc((size_t)frames + 1, 9);
  z->log_at = calloc((size_t)frames + 2, sizeof(u32));
  for (i = 0; states && when && z->volumes && z->heights && z->tones && z->log_at && i < frames && !out->failed && !(stop && *stop); i++) {
    u64 state = z->state ^ (u64)(z->page[0] + 1) << 32 ^ (u64)(z->page[1] + 1) << 48;
    if (state == 0)
      state = 1;
    for (slot = (u32)(state ^ state >> 32) & mask; states[slot] && states[slot] != state; slot = (slot + 1) & mask)
      ;
    if (states[slot]) {
      *loop = when[slot];
      break;
    }
    states[slot] = state;
    when[slot] = i;
    z->frame = i;
    memset(z->struck, 0, sizeof(z->struck));
    if (!run(z, kss->play_adr, 3000000) && ++missed > 3)
      break;
    look_at_chips(z);
    look_at_volumes(z, z->volumes + (size_t)i * VOICES);
    look_at_heights(z, z->heights + (size_t)i * VoiceOPLL);
    for (slot = 0; slot < VOICES; slot++)
      if (z->struck[slot])
        z->volumes[(size_t)i * VOICES + slot] |= STRUCK;
    for (slot = 0; slot < 9; slot++)
      z->tones[(size_t)i * 9 + slot] = z->opll[0x30 + slot].v >> 4;
    z->log_at[i + 1] = z->log_count;
  }
  *read = i;
  free(states);
  free(when);
  if (out->failed || (stop && *stop)) {
    Z_delete(z);
    return NULL;
  }
  return z;
}

static void MARKS_free(MARKS *marks) {
  free(marks->marks);
  free(marks->points);
  memset(marks, 0, sizeof(*marks));
}

/* ---------------------------------------------------------------- reconnaître la partition */

typedef struct { u32 key, turn, where; } READ; /* une lecture, rangée par instruction ou par endroit */

static int by_read(const void *a, const void *b) {
  const READ *x = a, *y = b;
  if (x->key != y->key)
    return x->key < y->key ? -1 : 1;
  return x->turn < y->turn ? -1 : x->turn > y->turn;
}

static int by_value(const void *a, const void *b) {
  const u32 x = *(const u32 *)a, y = *(const u32 *)b;
  return x < y ? -1 : x > y;
}

static int is_next(u32 from, u32 to) { return to > from && to - from <= NEAR && from >> 16 == to >> 16; }

/* Des lectures de même clé, dans l'ordre : combien d'endroits différents, et combien de pas en avant */
static u32 walk(const READ *reads, u32 count, u32 *scratch, u32 *forward) {
  u32 i, different = 0;
  *forward = 0;
  for (i = 0; i < count; i++) {
    scratch[i] = reads[i].where;
    if (i)
      *forward += is_next(reads[i - 1].where, reads[i].where);
  }
  qsort(scratch, count, sizeof(u32), by_value);
  for (i = 0; i < count; i++)
    different += i == 0 || scratch[i] != scratch[i - 1];
  return different;
}

/* Range les lectures d'une voie et enlève les doublons. region : NULL, la clé est l'instruction ; sinon, le bloc d'octets */
static u32 collect(const MARKS *marks, int voice, READ *reads, const u32 *regions, u32 region_count) {
  u32 i, j, n = 0, kept = 0;
  for (i = 0; i < marks->count; i++) {
    const MARK *mark = &marks->marks[i];
    if (mark->voice != voice)
      continue;
    for (j = 0; j < mark->count; j++) {
      const POINT *point = &marks->points[mark->first + j];
      READ *read = &reads[n++];
      read->key = point->reader;
      read->turn = point->turn;
      read->where = point->where;
      if (regions) {
        u32 low = 0, high = region_count;
        while (high - low > 1) {
          const u32 middle = (low + high) / 2;
          if (regions[middle] <= point->where) low = middle;
          else high = middle;
        }
        read->key = low;
      }
    }
  }
  qsort(reads, n, sizeof(READ), by_read);
  for (i = 0; i < n; i++)
    if (i == 0 || reads[i].key != reads[i - 1].key || reads[i].turn != reads[i - 1].turn)
      reads[kept++] = reads[i];
  return kept;
}

typedef struct { double different, forward, count, prepared; } VOTE;

/* Chaque voie vote pour les instructions qui avancent dans une partition */
static int vote(const MARKS *marks, VOTE *votes) {
  READ *reads = malloc((marks->point_count + 1) * sizeof(READ));
  u32 *scratch = malloc((marks->point_count + 1) * sizeof(u32));
  int voice, ok = reads && scratch;
  for (voice = 0; ok && voice < VOICES; voice++) {
    const u32 count = collect(marks, voice, reads, NULL, 0);
    u32 i, j, k, forward, different;
    for (i = 0; i < count; i = j) {
      VOTE *v = &votes[reads[i].key];
      for (j = i; j < count && reads[j].key == reads[i].key; j++)
        ;
      different = walk(reads + i, j - i, scratch, &forward);
      v->different += different;
      v->forward += j - i > 1 ? (double)forward / (j - i - 1) * (j - i) : 0;
      v->count += j - i;
      for (k = i; k < j; k++)
        v->prepared += reads[k].where >> 16 == RAM_PAGE;
    }
  }
  free(reads);
  free(scratch);
  return ok;
}

static double weight_of(const VOTE *v) {
  double forward;
  if (v->count == 0)
    return 0;
  forward = v->forward / v->count;
  return v->different * forward * forward * sqrt(v->different / v->count) * (v->prepared > v->count / 2 ? 0.02 : 1);
}

static int by_length(const void *a, const void *b) { return *(const int *)a - *(const int *)b; }

/* Une voie qui change de hauteur à chaque image, et saute dans une table, joue un effet : on regroupe ce qui se suit sans
 * silence. Si elle avance octet après octet, ce sont de vraies notes, même très rapides. */
static int merge_effects(TRACK_NOTE *notes, int count) {
  int i, kept = 0, middle, ahead = 0, *lengths = count > 8 ? malloc(count * sizeof(int)) : NULL;
  if (lengths == NULL)
    return count;
  for (i = 0; i < count; i++) {
    lengths[i] = notes[i].length;
    ahead += i && notes[i].bank == notes[i - 1].bank && is_next(notes[i - 1].adr, notes[i].adr);
  }
  qsort(lengths, count, sizeof(int), by_length);
  middle = lengths[count / 2];
  free(lengths);
  if (middle > 1 || ahead > count / 2)
    return count;
  for (i = 0; i < count; i++) {
    TRACK_NOTE *before = kept ? &notes[kept - 1] : NULL;
    if (before && notes[i - 1].length == 1 && notes[i - 1].held == notes[i - 1].length && (before->note == -1) == (notes[i].note == -1)) {
      before->length += notes[i].length;
      before->held += notes[i].held;
    } else
      notes[kept++] = notes[i];
  }
  return kept;
}

/* Une note, et de quoi retrouver la suite dans la partition */
typedef struct { TRACK_NOTE n; u32 where; u16 reader; } FOUND;

/* Ce que fait une voie, image par image */
typedef struct { u8 *on, *extra; float *pitch; } LIFE;

static int note_number(int voice, int extra, float pitch) {
  return voice == VoiceDrums ? extra : extra & NOISE ? -2 : pitch > 0 ? (int)lrintf(pitch) : -1;
}

static void put_place(const Z *z, TRACK_NOTE *note, u32 where, u32 low, int size) {
  int k;
  note->bank = where >> 16 && where >> 16 != RAM_PAGE ? (int)(where >> 16) - 1 : -1;
  note->adr = where & 0xFFFF;
  note->from = low & 0xFFFF;
  note->count = size;
  for (k = 0; k < size; k++)
    note->bytes[k] = byte_at(z, low + k);
}

#define VOLUME(f) (z->volumes[(size_t)(f) * VOICES + voice] & 0x7F)
#define HIT(f) (z->volumes[(size_t)(f) * VOICES + voice] & STRUCK)

/* Un arpège se lit dans une table, hors de la partition. Le programme peut y passer une image après avoir lu la note : ce
 * n'en est pas une autre, puisque la partition reprend ensuite là où elle en était. Rend ce qu'il reste de notes. */
static int merge_detours(FOUND *notes, int count) {
  int i, kept = 0;
  u32 table = 0;
  for (i = 0; i < count; i++) {
    const FOUND *b = &notes[i], *a = kept ? &notes[kept - 1] : NULL, *c = i + 1 < count ? b + 1 : NULL;
    if (a && (c || b->where == table) && b->n.frame - a->n.frame <= 2 && a->n.note >= 0 && b->where != a->where && !is_next(a->where, b->where) &&
        (b->where == table || (is_next(a->where, c->where) && i + 2 < count && notes[i + 2].where == b->where))) {
      table = b->where; /* la même table revient : ce n'est pas un hasard */
      continue;
    }
    notes[kept++] = *b;
  }
  return kept;
}

/* Un tom ou une grosse caisse, fait avec une note : elle dégringole dès l'attaque, très vite et sans jamais remonter */
static int is_falling(const Z *z, int voice, const LIFE *life, const TRACK_NOTE *note, int frames) {
  const int from = note->frame, to = note->frame + note->held < frames ? note->frame + note->held : frames;
#define HEIGHT(f) z->heights[(size_t)(f) * VoiceOPLL + voice]
  int f, steps = 0;
  if (voice >= VoiceOPLL || note->note < 0 || note->held < 3 || note->held > 16)
    return 0;
  for (f = from; f < to; f++) {
    if (!life->on[f] || life->extra[f] & NOISE || HEIGHT(f) <= 0)
      return 0;
    if (f == from)
      continue;
    if (HEIGHT(f) > HEIGHT(f - 1) + 0.05f)
      return 0;
    steps += HEIGHT(f) < HEIGHT(f - 1) - 0.3f;
  }
  return steps >= 3 && HEIGHT(from) - HEIGHT(to - 1) >= 7 && HEIGHT(from) - HEIGHT(from + 2) >= 2;
#undef HEIGHT
}

/* Certaines partitions contiennent le vibrato lui-même : la hauteur y est réécrite presque à chaque image. Ce n'est qu'une
 * seule note, tant que rien ne la relance. Rend ce qu'il en reste. */
static int merge_vibrato(const Z *z, int voice, const LIFE *life, FOUND *notes, int count, int frames) {
  const int keyed = voice >= VoiceOPLL;
  int i, f, kept = 0, short_before = 0;
  int counts[3] = {0, 0, 0}; /* le temps passé un demi-ton dessous, sur la note, et un demi-ton dessus */
  if (voice == VoiceDrums)
    return count;
  for (i = 0; i < count; i++) {
    const int start = notes[i].n.frame, end = i + 1 < count ? notes[i + 1].n.frame : frames, brief = end - start <= 3;
    FOUND *before = kept ? &notes[kept - 1] : NULL;
    int same = before && (brief || short_before) && before->n.note >= 0 && notes[i].n.note >= 0 && abs(before->n.note - notes[i].n.note) <= 1;
    if (same && !brief && before->n.note != notes[i].n.note)
      same = 0; /* une vraie note, juste après un vibrato */
    if (same) { /* un vibrato bouge un peu la hauteur. Pas du tout : c'est une note répétée. D'un demi-ton : un trille.
                 * Avec une vraie touche, pas de doute : elle dit elle-même quand la note est relancée */
      const float move = fabsf(life->pitch[start] - life->pitch[start - 1]);
      same = keyed ? move < 1.3f : move > 0.002f && move < 0.75f;
    }
    for (f = start - 1; same && f <= start; f++)
      if (!life->on[f] || (keyed && f == start && HIT(f)))
        same = 0;
    if (same && start + 1 < end && keyed && HIT(start + 1))
      same = 0;
    if (same && !keyed && VOLUME(start) < 16 && VOLUME(start) > VOLUME(start - 1) + 1)
      same = 0;
    if (same) {
      counts[1 + notes[i].n.note - before->n.note] += end - start;
    } else {
      if (before && (counts[0] > counts[1] || counts[2] > counts[1]))
        before->n.note += counts[2] > counts[0] ? 1 : -1;
      notes[kept++] = notes[i];
      counts[0] = counts[2] = 0;
      counts[1] = end - start;
    }
    short_before = brief;
  }
  if (kept && (counts[0] > counts[1] || counts[2] > counts[1]))
    notes[kept - 1].n.note += counts[2] > counts[0] ? 1 : -1;
  return kept;
}

/* Une note répétée ne change pas la hauteur, et bien des programmes ne la réécrivent pas : seul le volume repart. On cherche
 * donc aussi, à l'intérieur de chaque note, les attaques et les changements de hauteur qui tiennent.
 * from : les notes trouvées par leur hauteur. Rend la liste complète, à libérer. */
static FOUND *add_attacks(const Z *z, int voice, const LIFE *life, int frames, const FOUND *from, int count, int *total) {
  const int keyed = voice >= VoiceOPLL; /* la FM a de vraies touches : relâchée puis enfoncée, c'est une attaque */
  FOUND *all = NULL;
  u32 room = 0;
  int i, n = 0;

  for (i = 0; i < count; i++) {
    const int end = i + 1 < count ? from[i + 1].n.frame : frames;
    u32 cursor = from[i].where;
    int f, silent = 0, start = from[i].n.frame, moved = 0, hit = HIT(start) != 0, read_at = -9, piece = start;
    u32 low = 0, high = 0;
    float pitch;
    if (!grow((void **)&all, &room, n + 1, sizeof(FOUND)))
      goto failed;
    all[n++] = from[i];
    pitch = from[i].n.note >= 0 && voice != VoiceDrums ? from[i].n.note : 0;
    for (f = start + 1; f < end; f++) {
      int attack = 0, k;
      /* Le programme a-t-il avancé dans la partition ? */
      if (from[i].n.count) {
        u32 back = 0;
        for (k = z->log_at[f]; k < (int)z->log_at[f + 1]; k++) {
          const u32 where = z->log[k].where;
          if (z->log[k].reader != from[i].reader)
            continue;
          if (is_next(cursor, where)) {
            if (read_at != f)
              low = where;
            cursor = high = where;
            read_at = f;
          } else if (where <= cursor && cursor - where < 64 && where >> 16 == cursor >> 16)
            back = where;
        }
        if (read_at != f && back) /* une boucle dans la partition */
          cursor = low = high = back, read_at = f;
      }
      if (!life->on[f]) {
        silent++;
        moved = 0;
        continue;
      }
      if (silent)
        attack = keyed || silent > 1 || f - read_at < 2;
      else if (f - read_at < 2 && f - piece > 2 && VOLUME(f) < 16 && VOLUME(f) > VOLUME(f - 1) + 1)
        attack = 1; /* le volume remonte au moment où il lit la suite */
      if (keyed && HIT(f)) { /* la touche est frappée : une nouvelle note, sauf si c'est le départ de celle-ci */
        attack = hit || f - piece >= 4;
        hit = 1;
      } else if (keyed && attack && !silent)
        attack = 0;
      if (silent && f - start < 4 && all[n - 1].n.note != -1 && piece == start && all[n - 1].n.held < 0)
        attack = 0;
      silent = 0;
      /* Une autre hauteur qui dure : ce n'est ni un vibrato ni un arpège */
      if (!attack && voice != VoiceDrums && !(life->extra[f] & NOISE) && pitch > 0 && life->pitch[f] > 0) {
        if (fabsf(life->pitch[f] - pitch) > 0.8f && (moved == 0 || fabsf(life->pitch[f] - life->pitch[f - 1]) < 0.3f))
          moved++;
        else
          moved = 0;
        if (moved == 6 && lrintf(life->pitch[f]) != lrintf(pitch))
          attack = 2;
      }
      if (attack) {
        const int at = attack == 2 ? f - 5 : f;
        FOUND *fresh;
        if (at == start && all[n - 1].n.note == -1) { /* rien ne s'entendait encore : c'est la même note */
          all[n - 1].n.note = note_number(voice, life->extra[f], life->pitch[f]);
          pitch = life->pitch[f];
          moved = 0;
          continue;
        }
        if (!grow((void **)&all, &room, n + 1, sizeof(FOUND)))
          goto failed;
        fresh = &all[n++];
        memset(fresh, 0, sizeof(*fresh));
        fresh->n.frame = at;
        fresh->n.note = note_number(voice, life->extra[f], life->pitch[f]);
        fresh->n.bank = -1;
        fresh->reader = from[i].reader;
        fresh->where = cursor;
        if (high && f - read_at < 8 && read_at > piece)
          put_place(z, &fresh->n, high, high - low < TRACK_BYTES ? low : high, high - low < TRACK_BYTES ? high - low + 1 : 1);
        high = 0;
        piece = at;
        hit = 1;
        pitch = voice == VoiceDrums ? 0 : life->pitch[f];
        moved = 0;
      }
    }
  }
  /* Ce qu'on entend de chacune */
  for (i = 0; i < n; i++) {
    const int end = i + 1 < n ? all[i + 1].n.frame : frames;
    int f, last = all[i].n.frame;
    for (f = all[i].n.frame; f < end; f++)
      if (life->on[f])
        last = f + 1;
      else if (last > all[i].n.frame && f - last >= 2)
        break;
    all[i].n.length = end - all[i].n.frame;
    all[i].n.held = all[i].n.note == -1 ? 0 : last - all[i].n.frame;
  }
  *total = n;
  return all;
failed:
  free(all);
  *total = -1;
  return NULL;
}

/* Les notes d'une voie. Rend leur nombre, -1 si la mémoire manque */
static int follow(const Z *z, const MARKS *marks, int voice, const double *weights, int frames, TRACK_NOTE **out) {
  FOUND *notes = malloc((marks->count + 1) * sizeof(FOUND)), *all = NULL;
  LIFE life = {calloc(frames + 1, 1), calloc(frames + 1, 1), calloc(frames + 1, sizeof(float))};
  TRACK_NOTE *result = NULL;
  const MARK *before = NULL;
  READ *reads = malloc((marks->point_count + 1) * sizeof(READ));
  u32 *scratch = malloc((marks->point_count + 1) * sizeof(u32)), *regions = malloc((marks->point_count + 1) * sizeof(u32));
  float *worth = NULL;
  u32 i, j, count, region_count = 0, last_turn = 0;
  int found = 0, seen = 0;
  double best_reader = 0;

  if (reads == NULL || scratch == NULL || regions == NULL || notes == NULL || !life.on || !life.extra || !life.pitch)
    goto failed;
  /* 1. Les blocs d'octets voisins que cette voie visite, et l'allure de sa visite dans chacun */
  count = collect(marks, voice, reads, NULL, 0);
  for (i = 0; i < count; i++)
    scratch[i] = reads[i].where, best_reader = fmax(best_reader, weights[reads[i].key]);
  qsort(scratch, count, sizeof(u32), by_value);
  for (i = 0; i < count; i++)
    if (i == 0 || (scratch[i] != scratch[i - 1] && !is_next(scratch[i - 1], scratch[i])))
      regions[region_count++] = scratch[i];
  worth = calloc(region_count + 1, sizeof(float));
  if (worth == NULL)
    goto failed;
  count = collect(marks, voice, reads, regions, region_count);
  for (i = 0; i < count; i = j) {
    u32 forward, different;
    double ahead;
    for (j = i; j < count && reads[j].key == reads[i].key; j++)
      ;
    different = walk(reads + i, j - i, scratch, &forward);
    ahead = j - i > 1 ? (double)forward / (j - i - 1) : 0;
    worth[reads[i].key] = pow(different * ahead * ahead * different / (j - i) + 0.05, 0.25);
  }

  /* 2. À chaque changement, l'octet le plus vraisemblable : d'abord le bon lecteur, puis le bon bloc, puis le plus récent */
  for (i = 0; i < marks->count; i++) {
    const MARK *mark = &marks->marks[i];
    const POINT *best = NULL;
    double top = 0, high = 0, value[KEEP];
    if (mark->voice != voice)
      continue;
    if (before) {
      int f;
      for (f = before->frame; f < mark->frame; f++)
        life.on[f] = before->on != 0, life.extra[f] = before->extra, life.pitch[f] = before->pitch;
    }
    before = mark;
    for (j = 0; j < mark->count; j++)
      top = fmax(top, weights[marks->points[mark->first + j].reader]);
    for (j = 0; j < mark->count; j++) {
      const POINT *point = &marks->points[mark->first + j];
      u32 low = 0, end = region_count;
      value[j] = -1;
      if (weights[point->reader] < top * 0.3)
        continue;
      while (end - low > 1) {
        const u32 middle = (low + end) / 2;
        if (regions[middle] <= point->where) low = middle;
        else end = middle;
      }
      value[j] = weights[point->reader] * worth[low];
      high = fmax(high, value[j]);
    }
    for (j = 0; j < mark->count; j++) {
      const POINT *point = &marks->points[mark->first + j];
      if (value[j] >= high * 0.999 && value[j] >= 0 && (best == NULL || point->turn > best->turn))
        best = point;
    }
    if (found && top < best_reader * 0.15)
      best = NULL; /* un vibrato, une enveloppe : la note continue */
    if (best && best->turn != last_turn) {
      FOUND *fresh = &notes[found++];
      TRACK_NOTE *note = &fresh->n;
      last_turn = best->turn;
      memset(fresh, 0, sizeof(*fresh));
      note->frame = mark->frame;
      note->note = -1;
      fresh->where = best->where;
      fresh->reader = best->reader;
      put_place(z, note, best->where, best->low, best->size);
      seen = 0;
    }
    /* 3. Ce qu'on entend : la note peut partir une ou deux images après avoir été lue */
    if (found) {
      TRACK_NOTE *note = &notes[found - 1].n;
      if (mark->on && !seen && mark->frame - note->frame < 4) {
        seen = 1;
        note->note = note_number(voice, mark->extra, mark->pitch);
      }
    }
  }
  if (before)
    for (j = before->frame; (int)j < frames; j++)
      life.on[j] = before->on != 0, life.extra[j] = before->extra, life.pitch[j] = before->pitch;

  /* 4. Les attaques que la hauteur ne montre pas */
  if (found) {
    found = merge_detours(notes, found);
    found = merge_vibrato(z, voice, &life, notes, found, frames);
    all = add_attacks(z, voice, &life, frames, notes, found, &found);
    if (found < 0 || (result = malloc((found + 1) * sizeof(TRACK_NOTE))) == NULL)
      goto failed;
    for (i = 0; (int)i < found; i++)
      result[i] = all[i].n;
    found = merge_effects(result, found);
  }
  for (i = 0; voice != VoiceDrums && (int)i < found; i++)
    result[i].falls = is_falling(z, voice, &life, &result[i], frames);
  /* Le volume : le plus fort au début de la note. Une attaque douce met quelques images à monter */
  for (i = 0; (int)i < found; i++) {
    const int last = result[i].frame + (result[i].held < 8 ? result[i].held : 8);
    int f;
    for (f = result[i].frame; result[i].note != -1 && (f == result[i].frame || f < last) && f < frames; f++)
      if (VOLUME(f) > result[i].volume)
        result[i].volume = VOLUME(f);
    if (voice >= VoiceOPLL && voice < VoiceDrums)
      result[i].tone = z->tones[(size_t)result[i].frame * 9 + voice - VoiceOPLL];
  }
#undef VOLUME
  *out = result;
  free(all);
  free(notes);
  free(life.on);
  free(life.extra);
  free(life.pitch);
  free(worth);
  free(regions);
  free(scratch);
  free(reads);
  return found;
failed:
  free(worth);
  free(all);
  free(notes);
  free(result);
  free(life.on);
  free(life.extra);
  free(life.pitch);
  free(regions);
  free(scratch);
  free(reads);
  return -1;
}

static void name_voice(int voice, TRACK_VOICE *to) {
  static const struct { int first, chip; } chips[] = {{VoiceWave, TRACK_MOON_WAVE}, {VoiceMoon, TRACK_MOON_FM}, {VoiceOPL, TRACK_OPL},
      {VoiceDrums, TRACK_DRUMS}, {VoiceOPLL, TRACK_OPLL}, {VoiceSCC, TRACK_SCC}, {VoicePSG, TRACK_PSG}};
  int i = 0;
  while (voice < chips[i].first)
    i++;
  to->chip = chips[i].chip;
  to->number = voice - chips[i].first + 1;
}

/* Une empreinte de ce que joue un morceau à son début */
static uint32_t print_of(const MARKS *marks, int frames) {
  uint32_t hash = 2166136261u;
  u32 i;
  for (i = 0; i < marks->count && marks->marks[i].frame < frames; i++) {
    const MARK *m = &marks->marks[i];
    const int all[5] = {m->frame, m->voice, m->on, m->extra, (int)lrintf(m->pitch * 100)};
    int j;
    for (j = 0; j < 5; j++)
      hash = (hash ^ (uint32_t)all[j]) * 16777619u;
  }
  return hash;
}

TRACK_SONG *TRACK_read(const KSS *kss, int song, int frames, const int *others, int other_count, const volatile int *stop) {
  enum { HELP_FRAMES = 1200 }; /* vingt secondes des autres suffisent */
  MARKS marks;
  TRACK_SONG *result = NULL;
  VOTE *votes = calloc(0x10000, sizeof(VOTE));
  double *weights = calloc(0x10000, sizeof(double));
  uint32_t prints[16];
  int read, loop, i, known = 0, ok = votes && weights;
  Z *z = NULL;

  z = ok ? play(kss, song, frames, &marks, &read, &loop, stop) : NULL;
  if (z)
    prints[known++] = print_of(&marks, HELP_FRAMES - 60);
  for (i = 0; z && !(stop && *stop) && i < other_count; i++) {
    MARKS help;
    int ignored, never, k;
    Z *other;
    if (others[i] == song)
      continue;
    other = play(kss, others[i], HELP_FRAMES, &help, &ignored, &never, stop);
    if (other) {
      /* Bien des fichiers jouent le même morceau à tous les numéros : l'écouter dix fois n'apprend rien, et fausse le vote */
      const uint32_t print = print_of(&help, HELP_FRAMES - 60);
      for (k = 0; k < known && prints[k] != print; k++)
        ;
      if (k == known) {
        vote(&help, votes);
        if (known < 16)
          prints[known++] = print;
      }
    }
    Z_delete(other);
    MARKS_free(&help);
  }
  if (z && !(stop && *stop) && vote(&marks, votes) && (result = calloc(1, sizeof(*result)))) {
    result->frames = read;
    result->loop = loop;
    result->reader = -1;
    for (i = 0; i < 0x10000; i++) {
      weights[i] = weight_of(&votes[i]);
      if (weights[i] > (result->reader < 0 ? 0 : weights[result->reader]))
        result->reader = i;
    }
    for (i = 0; i < VOICES; i++) {
      TRACK_NOTE *mine = NULL, *more;
      const int count = follow(z, &marks, i, weights, read, &mine);
      int j, audible = 0;
      for (j = 0; j < count; j++) {
        mine[j].voice = result->voice_count;
        audible += mine[j].note != -1;
      }
      if (audible) { /* sinon, une voie muette */
        more = realloc(result->notes, (result->note_count + count) * sizeof(TRACK_NOTE));
        if (more == NULL) {
          free(mine);
          break;
        }
        result->notes = more;
        memcpy(more + result->note_count, mine, count * sizeof(TRACK_NOTE));
        name_voice(i, &result->voices[result->voice_count]);
        result->voices[result->voice_count].first = result->note_count;
        result->voices[result->voice_count++].count = count;
        result->note_count += count;
      }
      free(mine);
    }
  }
  Z_delete(z);
  if (ok)
    MARKS_free(&marks);
  free(votes);
  free(weights);
  return result;
}

void TRACK_delete(TRACK_SONG *song) {
  if (song)
    free(song->notes);
  free(song);
}

int TRACK_fold(const TRACK_SONG *song, int frame) {
  if (frame < song->frames || song->loop < 0 || song->loop >= song->frames)
    return frame;
  return song->loop + (frame - song->loop) % (song->frames - song->loop);
}
