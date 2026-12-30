#include "vgm.h"
#include "kss/kss_zip.h"
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

#define BIGGEST (64u * 1024 * 1024) /* une fois décompressé */

static uint32_t rd16(const uint8_t *p) { return p[0] | (uint32_t)p[1] << 8; }
static uint32_t rd32(const uint8_t *p) { return rd16(p) | rd16(p + 2) << 16; }

/* ------------------------------------------------------------------------------------------------------------------
 * Le fichier
 * --------------------------------------------------------------------------------------------------------------- */
int VGM_is_vgm(const uint8_t *data, uint32_t size) {
  uint8_t start[4];
  z_stream z;
  if (size < 0x40)
    return size >= 18 && data[0] == 0x1f && data[1] == 0x8b;
  if (memcmp(data, "Vgm ", 4) == 0)
    return 1;
  if (data[0] != 0x1f || data[1] != 0x8b)
    return 0;
  memset(&z, 0, sizeof(z));
  if (inflateInit2(&z, 16 + MAX_WBITS) != Z_OK)
    return 0;
  z.next_in = (Bytef *)data;
  z.avail_in = size;
  z.next_out = start;
  z.avail_out = 4;
  inflate(&z, Z_SYNC_FLUSH);
  inflateEnd(&z);
  return z.avail_out == 0 && memcmp(start, "Vgm ", 4) == 0;
}

/* Le contenu, décompressé s'il le faut. À libérer. */
static uint8_t *unpack(const uint8_t *data, uint32_t size, uint32_t *length) {
  uint8_t *out = NULL;
  uint32_t room;
  z_stream z;
  int r = Z_OK;

  if (!VGM_is_vgm(data, size))
    return NULL;
  if (data[0] == 'V') {
    if ((out = malloc(size)) != NULL)
      memcpy(out, data, size);
    *length = size;
    return out;
  }
  memset(&z, 0, sizeof(z));
  if (inflateInit2(&z, 16 + MAX_WBITS) != Z_OK)
    return NULL;
  z.next_in = (Bytef *)data;
  z.avail_in = size;
  for (room = 1u << 18; r == Z_OK && room <= BIGGEST; room *= 2) {
    uint8_t *more = realloc(out, room);
    if (!more)
      break;
    out = more;
    z.next_out = out + z.total_out;
    z.avail_out = room - (uint32_t)z.total_out;
    r = inflate(&z, Z_NO_FLUSH);
  }
  *length = (uint32_t)z.total_out;
  inflateEnd(&z);
  if (r != Z_STREAM_END && !(r == Z_BUF_ERROR || r == Z_DATA_ERROR)) { /* un fichier coupé se joue jusqu'à la coupure */
    free(out);
    return NULL;
  }
  if (*length < 0x40 || memcmp(out, "Vgm ", 4) != 0) {
    free(out);
    return NULL;
  }
  return out;
}

static uint32_t version(const uint8_t *d) { return rd32(d + 8); }

static uint32_t start_of(const uint8_t *d, uint32_t size) {
  const uint32_t jump = version(d) >= 0x150 ? rd32(d + 0x34) : 0;
  return jump >= 0x0c && jump < size - 0x34 ? 0x34 + jump : 0x40;
}

/* Un champ de l'en-tête, 0 s'il n'existait pas encore dans cette version */
static uint32_t field(const uint8_t *d, uint32_t size, uint32_t at) {
  const uint32_t end = start_of(d, size);
  return at + 4 <= end && at + 4 <= size && (at < 0x38 || version(d) >= 0x151) ? rd32(d + at) : 0;
}

/* Octets qui suivent une commande, -1 si elle n'existe pas. Tout est là, même les puces qu'on n'a pas : on peut les sauter. */
static int operands(const uint8_t *d, uint32_t size, uint32_t pos) {
  const int c = d[pos];
  if (c < 0x30)
    return -1;
  if (c <= 0x3f || c == 0x4f || c == 0x50 || c == 0x94)
    return 1;
  if (c <= 0x4e)
    return version(d) >= 0x160 ? 2 : 1;
  if ((0x51 <= c && c <= 0x5f) || c == 0x61 || (0xa0 <= c && c <= 0xbf))
    return 2;
  if (c == 0x62 || c == 0x63 || c == 0x66 || (0x70 <= c && c <= 0x8f))
    return 0;
  if (c == 0x67) {
    uint32_t length;
    if (size - pos < 7)
      return -1;
    length = rd32(d + pos + 3) & 0x7fffffff;
    return length <= size - pos - 7 ? (int)(length + 6) : -1;
  }
  switch (c) {
  case 0x64: return 3;
  case 0x68: return 11;
  case 0x90: case 0x91: case 0x95: return 4;
  case 0x92: return 5;
  case 0x93: return 10;
  }
  if (c >= 0xe0)
    return 4;
  return c >= 0xc0 ? 3 : -1;
}

static uint32_t wait_of(const uint8_t *p) {
  const int c = p[0];
  return c == 0x61 ? rd16(p + 1) : c == 0x62 ? 735 : c == 0x63 ? 882 : (c & 0xf0) == 0x70 ? (c & 15) + 1u : (c & 0xf0) == 0x80 ? c & 15u : 0;
}

/* ------------------------------------------------------------------------------------------------------------------
 * Ce qu'il joue
 * --------------------------------------------------------------------------------------------------------------- */
enum { USES_PSG = 1, USES_SCC = 2, USES_OPLL = 4, USES_Y8950 = 8, USES_OPL1 = 16, USES_OPL2 = 32, USES_OPL4 = 64, USES_SNG = 128, SAYS_NEW2 = 256 };

typedef struct {
  uint32_t uses;
  const char *chip; /* la première puce qui manque */
  uint64_t total, before; /* en échantillons ; before : ce qui précède la boucle */
  uint32_t loop;    /* position de la boucle, 0 : aucune */
} SCAN;

static const char *stranger(const uint8_t *p) {
  static const char *const b0[16] = {"RF5C68", "RF5C164", "PWM", "Game Boy DMG", "NES APU", "MultiPCM", "uPD7759", "OKIM6258",
                                     "OKIM6295", "HuC6280", "K053260", "Pokey", "WonderSwan", "SAA1099", "ES5506", "GA20"};
  const int c = p[0];
  if (c == 0x30 || c == 0x3f)
    return "2 x SN76489";
  if (c == 0x40)
    return "Mikey";
  if (c == 0x52 || c == 0x53)
    return "YM2612";
  if (0x80 <= c && c <= 0x8f)
    return "YM2612";
  if (0xa1 <= c && c <= 0xaf) { /* la même puce en double */
    static const char *const twin[15] = {"2 x YM2413", "YM2612", "YM2612", "YM2151", "YM2203", "YM2608", "YM2608", "YM2610",
                                         "YM2610", "2 x YM3812", "2 x YM3526", "2 x Y8950", "YMZ280B", "YMF262", "YMF262"};
    return twin[c - 0xa1];
  }
  switch (c) {
  case 0x54: return "YM2151";
  case 0x55: return "YM2203";
  case 0x56: case 0x57: return "YM2608";
  case 0x58: case 0x59: return "YM2610";
  case 0x5d: return "YMZ280B";
  case 0x5e: case 0x5f: return "YMF262";
  case 0x93: case 0x95: return "PCM"; /* des samples envoyés à une puce au vol */
  case 0xc0: return "Sega PCM";
  case 0xc1: return "RF5C68";
  case 0xc2: return "RF5C164";
  case 0xc3: return "MultiPCM";
  case 0xc4: return "QSound";
  case 0xc5: return "SCSP";
  case 0xc6: return "WonderSwan";
  case 0xc7: return "VSU";
  case 0xc8: return "X1-010";
  case 0xd1: return "YMF271";
  case 0xd3: return "K054539";
  case 0xd4: return "C140";
  case 0xd5: return "ES5503";
  case 0xd6: return "ES5506";
  case 0xe1: return "C352";
  }
  return 0xb0 <= c && c <= 0xbf ? b0[c - 0xb0] : NULL;
}

static void scan(const uint8_t *d, uint32_t size, SCAN *s) {
  const uint32_t loop = rd32(d + 0x1c) ? 0x1c + rd32(d + 0x1c) : 0;
  uint32_t pos = start_of(d, size);
  int n;
  memset(s, 0, sizeof(*s));
  while (pos < size && d[pos] != 0x66 && (n = operands(d, size, pos)) >= 0 && (uint32_t)n < size - pos) {
    const uint8_t *p = d + pos;
    const char *missing = NULL;
    if (pos == loop) {
      s->loop = pos;
      s->before = s->total;
    }
    switch (p[0]) {
    case 0x50: /* muet, il ne compte pas */
      if ((p[1] & 0x90) == 0x90 && (p[1] & 15) < 15)
        s->uses |= USES_SNG;
      break;
    case 0x51: s->uses |= USES_OPLL; break;
    case 0x5a: s->uses |= USES_OPL2; break;
    case 0x5b: s->uses |= USES_OPL1; break;
    case 0x5c: s->uses |= USES_Y8950; break;
    case 0xa0:
      if (p[1] & 0x80)
        missing = "2 x AY-3-8910";
      else
        s->uses |= USES_PSG;
      break;
    case 0xd0:
      if (p[1] & 0x80)
        missing = "2 x YMF278B";
      else
        s->uses |= USES_OPL4 | (p[1] == 1 && p[2] == 5 ? SAYS_NEW2 : 0);
      break;
    case 0xd2:
      if (p[1] & 0x80)
        missing = "2 x SCC";
      else
        s->uses |= USES_SCC;
      break;
    default:
      missing = stranger(p);
    }
    if (missing && !s->chip)
      s->chip = missing;
    s->total += wait_of(p);
    pos += n + 1;
  }
  if (s->total == s->before) /* une boucle vide tournerait sans fin */
    s->loop = 0;
  if (!s->loop)
    s->before = s->total;
  if (!s->chip) {
    const uint32_t opl = s->uses & (USES_Y8950 | USES_OPL1 | USES_OPL2);
    if (s->uses & USES_PSG && s->uses & USES_SNG)
      s->chip = "AY-3-8910 + SN76489"; /* ils partagent les mêmes pistes */
    else if (s->uses & USES_SNG && s->uses & USES_OPL4)
      s->chip = "SN76489 + YMF278B";
    else if (opl & (opl - 1))
      s->chip = "2 x OPL";
  }
}

/* Le texte du bloc Gd3, en UTF-16 : le titre en anglais, sinon en japonais */
static void read_title(const uint8_t *d, uint32_t size, char *out, size_t room) {
  const uint32_t jump = rd32(d + 0x14);
  uint32_t at, end, part;
  size_t n = 0;
  if (!jump || jump > size - 0x14 || size - 0x14 - jump < 12 || memcmp(d + 0x14 + jump, "Gd3 ", 4) != 0)
    return;
  at = 0x14 + jump + 12;
  end = rd32(d + at - 4) < size - at ? at + rd32(d + at - 4) : size;
  for (part = 0; part < 2 && n == 0; part++) {
    for (; end - at >= 2 && rd16(d + at); at += 2) {
      uint32_t c = rd16(d + at);
      if (0xd800 <= c && c < 0xdc00 && end - at >= 4 && (rd16(d + at + 2) & 0xfc00) == 0xdc00) {
        c = 0x10000 + ((c & 0x3ff) << 10) + (rd16(d + at + 2) & 0x3ff);
        at += 2;
      } else if (0xd800 <= c && c < 0xe000)
        c = '?';
      if (c < 32)
        c = ' ';
      if (n + 5 > room)
        continue;
      if (c < 0x80)
        out[n++] = (char)c;
      else {
        const int more = c < 0x800 ? 1 : c < 0x10000 ? 2 : 3;
        int i;
        out[n++] = (char)((0xff00 >> (more + 1) & 0xff) | c >> (6 * more));
        for (i = more - 1; i >= 0; i--)
          out[n++] = (char)(0x80 | (c >> (6 * i) & 63));
      }
    }
    at += end - at >= 2 ? 2 : 0;
    while (n && out[n - 1] == ' ')
      n--;
  }
  out[n] = '\0';
}

int VGM_read_info(const char *path, VGM_INFO *info) {
  uint32_t size = 0, length = 0;
  uint8_t *file = KSSZIP_read_file(path, &size, NULL), *data = file ? unpack(file, size, &length) : NULL;
  memset(info, 0, sizeof(*info));
  if (data) {
    SCAN s;
    scan(data, length, &s);
    read_title(data, length, info->title, sizeof(info->title));
    info->chip = s.chip;
    info->seconds = s.total / 44100.0;
    info->loop = s.loop ? (s.total - s.before) / 44100.0 : 0.0;
    info->ok = !s.chip && s.total > 0;
  }
  free(data);
  free(file);
  return info->ok;
}

KSS *VGM_to_kss(const uint8_t *data, uint32_t size) {
  uint32_t length = 0;
  uint8_t *d = unpack(data, size, &length);
  KSS *kss = NULL;
  SCAN s;
  if (!d)
    return NULL;
  scan(d, length, &s);
  if (!s.chip && s.total > 0 && (kss = KSS_new(d, length)) != NULL) {
    kss->type = VGMDATA;
    kss->fmpac = kss->fmunit = (s.uses & USES_OPLL) != 0;
    kss->msx_audio = (s.uses & (USES_Y8950 | USES_OPL1 | USES_OPL2)) != 0;
    kss->sn76489 = s.uses & USES_SNG ? 2 : 0;
    kss->mode = kss->sn76489 ? KSS_SEGA : KSS_MSX;
    kss->pal_mode = version(d) >= 0x101 && rd32(d + 0x24) == 50;
    kss->loop_detectable = s.loop != 0;
    kss->device_flag = (uint8_t)(s.uses & 0x7f);
    kss->bank_offset = (s.uses & SAYS_NEW2) != 0;
  }
  free(d);
  return kss;
}

/* ------------------------------------------------------------------------------------------------------------------
 * La lecture
 * --------------------------------------------------------------------------------------------------------------- */
/* Par les mêmes ports que le processeur : les frappes y sont comptées, voir vm.c */
static void out(VM *vm, uint32_t port, uint32_t value) { VM_write_io(vm, port, value); }

static void poke(VM *vm, uint32_t address, uint32_t value) { SCC_write(vm->scc, address, value); }

static void write_scc(VM *vm, int port, uint32_t a, uint32_t v) {
  const int plus = vm->scc->mode;
  const uint32_t base = plus ? 0xb800 : 0x9800;
  switch (port) {
  case 0:
    if (a < 0x80)
      poke(vm, base + a, v);
    if (plus && 0x60 <= a && a < 0x80)
      poke(vm, base + a + 0x20, v); /* sur la première SCC, les voies 4 et 5 ont la même onde */
    break;
  case 1:
    if (a < 10)
      poke(vm, base + (plus ? 0xa0 : 0x80) + a, v);
    break;
  case 2:
    if (a < 5)
      poke(vm, base + (plus ? 0xaa : 0x8a) + a, v);
    break;
  case 3:
    poke(vm, base + (plus ? 0xaf : 0x8f), v);
    break;
  case 4:
    if (a < (plus ? 0xa0u : 0x80u))
      poke(vm, base + a, v);
    break;
  case 5:
    poke(vm, base + (plus ? 0xc0 : 0xe0), v);
    break;
  }
}

/* Un bloc de samples : où il va dans la mémoire de la puce, puis les octets */
static void load_block(VGM_STATE *s, VM *vm, int type, const uint8_t *p, uint32_t length) {
  uint32_t total, start;
  if (length < 8 || (type != 0x84 && type != 0x87 && type != 0x88))
    return;
  total = rd32(p);
  start = rd32(p + 4);
  p += 8;
  length -= 8;
  if (type == 0x88) {
    if (start < 0x40000)
      OPL_ADPCM_writeRAM(vm->opl->adpcm, start, length < 0x40000 - start ? length : 0x40000 - start, p);
  } else if (type == 0x87)
    OPL4_load(vm->opl4, 1, start, p, length);
  else if (s->lent || !OPL4_has_rom(vm->opl4)) { /* la ROM de l'utilisateur passe avant */
    s->lent = 1;
    if (total)
      OPL4_load(vm->opl4, 0, start, p, length);
  }
}

/* Le morceau est fini : plus aucune note ne doit traîner */
static void hush(VM *vm, const KSS *song) {
  int i;
  for (i = 0; i < 3; i++) {
    out(vm, 0xa0, 8 + i);
    out(vm, 0xa1, 0);
  }
  SCC_writeReg(vm->scc, 0xe1, 0);
  for (i = 0; i < 9; i++) {
    out(vm, 0x7c, 0x20 + i);
    out(vm, 0x7d, vm->opll->reg[0x20 + i] & 0x0f);
    out(vm, 0xc0, 0xb0 + i);
    out(vm, 0xc1, vm->opl->reg[0xb0 + i] & 0x1f);
  }
  out(vm, 0x7c, 0x0e);
  out(vm, 0x7d, 0);
  out(vm, 0xc0, 0xbd);
  out(vm, 0xc1, 0);
  if (song->sn76489)
    for (i = 0; i < 4; i++)
      out(vm, 0x7f, 0x9f | i << 5);
  else if (vm->opl4->active) {
    for (i = 0; i < 18; i++) {
      const uint32_t a = i < 9 ? 0xb0 + i : 0x1b0 + i - 9;
      out(vm, i < 9 ? 0xc4 : 0xc6, a & 0xff);
      out(vm, i < 9 ? 0xc5 : 0xc7, vm->opl4->fm_reg[a] & 0x1f);
    }
    for (i = 0; i < 24; i++) {
      out(vm, 0x7e, 0x68 + i);
      out(vm, 0x7f, vm->opl4->wave_reg[0x68 + i] & 0x7f);
    }
  }
}

/* Une commande. La position a été vérifiée, ses octets sont tous là. */
static void obey(VGM_STATE *s, VM *vm, const uint8_t *p, int n) {
  switch (p[0]) {
  case 0x4f: out(vm, 0x06, p[1]); break;
  case 0x50:
    if (s->song->sn76489)
      out(vm, 0x7f, p[1]);
    break;
  case 0x51:
    out(vm, 0x7c, p[1]);
    out(vm, 0x7d, p[2]);
    break;
  case 0x5a: case 0x5b: case 0x5c:
    out(vm, 0xc0, p[1]);
    out(vm, 0xc1, p[2]);
    break;
  case 0x67:
    load_block(s, vm, p[2], p + 7, (uint32_t)n - 6);
    break;
  case 0xa0:
    if (p[1] < 16) {
      out(vm, 0xa0, p[1]);
      out(vm, 0xa1, p[2]);
    }
    break;
  case 0xd0:
    if (p[1] < 2) {
      out(vm, p[1] ? 0xc6 : 0xc4, p[2]);
      out(vm, p[1] ? 0xc7 : 0xc5, p[3]);
    } else if (p[1] == 2) {
      out(vm, 0x7e, p[2]);
      out(vm, 0x7f, p[3]);
    }
    break;
  case 0xd2:
    write_scc(vm, p[1], p[2], p[3]);
    break;
  }
}

void VGM_step(VGM_STATE *s, VM *vm, uint32_t rate, uint32_t vsync) {
  const KSS *song = s->song;
  const uint8_t *d = song ? song->data : NULL;
  const uint64_t whole = song ? (uint64_t)rate * (song->pal_mode ? 50 : 60) : 1;
  if (!song)
    return;
  while (s->wait <= 0 && !s->ended) {
    const uint32_t pos = s->pos;
    const int n = pos < song->size && d[pos] != 0x66 ? operands(d, song->size, pos) : -1;
    if (n < 0 || (uint32_t)n >= song->size - pos) { /* la fin, ou un fichier coupé */
      if (song->loop_detectable) {
        s->pos = 0x1c + rd32(d + 0x1c);
        vm->IO[LOOPIO] = (uint8_t)++s->loops;
      } else {
        s->ended = 1;
        hush(vm, song);
        vm->IO[STOPIO] = 1;
      }
      continue;
    }
    obey(s, vm, d + pos, n);
    s->wait += wait_of(d + pos);
    s->pos = pos + n + 1;
  }
  s->part += (uint64_t)44100 * vsync;
  s->wait -= (int64_t)(s->part / whole);
  s->part %= whole;
}

void VGM_reset(VGM_STATE *s, const KSS *song, VM *vm) {
  const int lent = s->lent;
  memset(s, 0, sizeof(*s));
  if (lent)
    OPL4_set_rom(vm->opl4, NULL, 0);
  OPL_setChipType(vm->opl, 0);
  if (song->type != VGMDATA) {
    VM_set_chip_clocks(vm, 0, 0, 0, 0, 0);
    return;
  }
  {
    const uint8_t *d = song->data;
    const uint32_t size = song->size, uses = song->device_flag, plus = field(d, size, 0x9c), opll = field(d, size, 0x10);
    const uint32_t kind = uses & USES_OPL2 ? 0x50 : uses & USES_OPL1 ? 0x54 : 0x58;
    uint32_t psg = field(d, size, 0x74) & 0x3fffffff;
    if (field(d, size, 0x78) >> 8 & 0x10 && (field(d, size, 0x78) & 0xff) >= 0x10)
      psg /= 2; /* la broche 26 du YM2149 */
    /* le PSG et la SCC du MSX reçoivent la moitié de l'horloge du processeur */
    VM_set_chip_clocks(vm, psg * 2, (plus & 0x3fffffff) * 2, opll & 0x3fffffff, field(d, size, kind) & 0x3fffffff,
                       song->sn76489 ? field(d, size, 0x0c) & 0x3fffffff : 0);
    if (opll >> 31)
      OPLL_reset_patch(vm->opll, OPLL_VRC7_TONE);
    if (uses & (USES_OPL1 | USES_OPL2))
      OPL_setChipType(vm->opl, uses & USES_OPL2 ? 2 : 1);
    if (plus >> 31) { /* une SCC+, dans son propre mode */
      SCC_write(vm->scc, 0xbffe, 0x20);
      SCC_write(vm->scc, 0xb000, 0x80);
    }
    if (uses & USES_OPL4 && !song->bank_offset) { /* la partie Wave ne répond qu'une fois ce bit mis */
      out(vm, 0xc6, 5);
      out(vm, 0xc7, 2);
    }
    s->pos = start_of(d, size);
    s->song = song;
  }
}
