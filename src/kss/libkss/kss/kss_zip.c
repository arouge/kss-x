/*
 * kss_zip.c - read files inside a .zip, in memory. See kss_zip.h.
 *
 * Sizes come from the central directory at the end of the zip: local headers don't always have them
 * (zips made by the Finder or by a stream leave them at zero).
 */
#include "kss_zip.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <zlib.h>

#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#endif

#define FILE_SIZE_MAX (256u * 1024 * 1024) /* of a zip, or of a file inside */

typedef struct {
  uint8_t *data;
  uint32_t size;
  uint32_t dir;   /* offset of the central directory */
  uint32_t count; /* entries in it */
} ZIP;

typedef struct {
  char name[KSSZIP_NAME_MAX];
  uint32_t flag, method, crc, packed, size, local;
} ENTRY;

static uint32_t rd16(const uint8_t *p) { return p[0] | (uint32_t)p[1] << 8; }
static uint32_t rd32(const uint8_t *p) { return rd16(p) | rd16(p + 2) << 16; }

static int lower(int c) { return 'A' <= c && c <= 'Z' ? c + 32 : c; }

static int same_ascii_nocase(const char *a, const char *b) {
  while (*a && lower((unsigned char)*a) == lower((unsigned char)*b)) {
    a++;
    b++;
  }
  return *a == '\0' && *b == '\0';
}

/* Accents have two spellings in Unicode, and the Mac mixes both: compare the text, not the bytes. */
static int same_name(const char *a, const char *b) {
  int same = same_ascii_nocase(a, b);
#ifdef __APPLE__
  if (!same) {
    CFStringRef x = CFStringCreateWithCString(NULL, a, kCFStringEncodingUTF8);
    CFStringRef y = CFStringCreateWithCString(NULL, b, kCFStringEncodingUTF8);
    if (x && y)
      same = CFStringCompare(x, y, kCFCompareCaseInsensitive | kCFCompareNonliteral) == kCFCompareEqualTo;
    if (x)
      CFRelease(x);
    if (y)
      CFRelease(y);
  }
#endif
  return same;
}

/* Copy a name of the zip as UTF-8. Old Japanese zips use Shift-JIS. */
static int copy_name(char *out, const uint8_t *p, uint32_t len) {
  if (len == 0 || len >= KSSZIP_NAME_MAX || memchr(p, 0, len))
    return 0;
#ifdef __APPLE__
  {
    static const CFStringEncoding enc[] = {kCFStringEncodingUTF8, kCFStringEncodingDOSJapanese,
                                           kCFStringEncodingDOSLatinUS};
    size_t i;
    for (i = 0; i < sizeof(enc) / sizeof(enc[0]); i++) {
      CFStringRef s = CFStringCreateWithBytes(NULL, p, len, enc[i], 0);
      if (s) {
        int ok = CFStringGetCString(s, out, KSSZIP_NAME_MAX, kCFStringEncodingUTF8);
        CFRelease(s);
        if (ok)
          return 1;
      }
    }
  }
#endif
  memcpy(out, p, len);
  out[len] = '\0';
  return 1;
}

static const char *base_name(const char *name) {
  const char *p = strrchr(name, '/');
  return p ? p + 1 : name;
}

static uint8_t *read_plain(const char *path, uint32_t *size) {
  struct stat st;
  uint8_t *buf;
  FILE *fp;

  if (stat(path, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > (off_t)FILE_SIZE_MAX)
    return NULL;
  if ((fp = fopen(path, "rb")) == NULL)
    return NULL;
  *size = (uint32_t)st.st_size;
  if ((buf = malloc(*size)) != NULL && fread(buf, 1, *size, fp) != *size) {
    free(buf);
    buf = NULL;
  }
  fclose(fp);
  return buf;
}

/* Find the central directory of the zip in memory. */
static int zip_init(ZIP *z, uint8_t *data, uint32_t size) {
  uint32_t p, stop;

  if (size < 22 || memcmp(data, "PK", 2) != 0)
    return 0;
  p = size - 22;
  stop = p > 0xffff ? p - 0xffff : 0; /* a comment may follow */
  for (;; p--) {
    if (memcmp(data + p, "PK\005\006", 4) == 0 && rd32(data + p + 16) <= p) {
      z->data = data;
      z->size = size;
      z->count = rd16(data + p + 10);
      z->dir = rd32(data + p + 16);
      return 1;
    }
    if (p == stop)
      return 0;
  }
}

/* Read the entry at *pos and move to the next one. -1: end or damaged zip, 0: to be skipped, 1: a file. */
static int zip_entry(const ZIP *z, uint32_t *pos, ENTRY *e) {
  const uint8_t *p = z->data + *pos;
  uint32_t len;

  if (*pos > z->size || z->size - *pos < 46 || memcmp(p, "PK\001\002", 4) != 0)
    return -1;
  len = rd16(p + 28);
  if (z->size - *pos - 46 < len)
    return -1;
  e->flag = rd16(p + 8);
  e->method = rd16(p + 10);
  e->crc = rd32(p + 16);
  e->packed = rd32(p + 20);
  e->size = rd32(p + 24);
  e->local = rd32(p + 42);
  *pos += 46 + len + rd16(p + 30) + rd16(p + 32);

  if (!copy_name(e->name, p + 46, len))
    return 0;
  if (e->name[strlen(e->name) - 1] == '/' || strncmp(e->name, "__MACOSX/", 9) == 0 ||
      strncmp(base_name(e->name), "._", 2) == 0)
    return 0;
  return 1;
}

static uint8_t *zip_extract(const ZIP *z, const ENTRY *e) {
  const uint8_t *p;
  uint32_t start;
  uint8_t *out;
  int ok = 0;

  /* not encrypted, a sane size, and all of it inside the zip */
  if ((e->flag & 1) || e->size == 0 || e->size > FILE_SIZE_MAX || e->local > z->size || z->size - e->local < 30)
    return NULL;
  p = z->data + e->local;
  if (memcmp(p, "PK\003\004", 4) != 0)
    return NULL;
  start = 30 + rd16(p + 26) + rd16(p + 28);
  if (z->size - e->local < start || z->size - e->local - start < e->packed)
    return NULL;
  p += start;

  if ((out = malloc(e->size)) == NULL)
    return NULL;
  if (e->method == 0) {
    if ((ok = e->packed == e->size))
      memcpy(out, p, e->size);
  } else if (e->method == 8) {
    z_stream s;
    memset(&s, 0, sizeof(s));
    if (inflateInit2(&s, -MAX_WBITS) == Z_OK) {
      s.next_in = (Bytef *)p;
      s.avail_in = e->packed;
      s.next_out = out;
      s.avail_out = e->size;
      ok = inflate(&s, Z_FINISH) == Z_STREAM_END && s.total_out == e->size;
      inflateEnd(&s);
    }
  }
  if (!ok || (uint32_t)crc32(crc32(0, NULL, 0), out, e->size) != e->crc) {
    free(out);
    return NULL;
  }
  return out;
}

/* 0: not music. The smaller, the better the choice when only the zip is given. */
static int music_rank(const char *name) {
  static const char *ext[] = {"kss", "mgs", "bgm", "mbm", "mpk", "opx", "vgm", "vgz"};
  const char *p = strrchr(base_name(name), '.');
  int i;
  for (i = 0; p && i < 8; i++)
    if (same_ascii_nocase(p + 1, ext[i]))
      return i + 1;
  return 0;
}

/* The wanted file, else the first music file by type, then by name. */
static int zip_find(const ZIP *z, const char *want, ENTRY *found) {
  uint32_t pos = z->dir, i;
  int best = 0, r, rank;
  ENTRY *e = malloc(sizeof(ENTRY));

  for (i = 0; e && i < z->count && (r = zip_entry(z, &pos, e)) >= 0; i++) {
    if (r == 0)
      continue;
    if (want) {
      /* the full name wins over the same name in some folder */
      rank = same_name(e->name, want) ? 1 : same_name(base_name(e->name), base_name(want)) ? 2 : 0;
      if (rank && (!best || rank < best)) {
        best = rank;
        *found = *e;
      }
    } else if ((rank = music_rank(e->name)) &&
               (!best || rank < best || (rank == best && strcmp(e->name, found->name) < 0))) {
      best = rank;
      *found = *e;
    }
  }
  free(e);
  return best;
}

int KSSZIP_is_archive(const char *path) {
  uint8_t id[4];
  struct stat st;
  FILE *fp;
  int ok;

  if (stat(path, &st) != 0 || !S_ISREG(st.st_mode) || (fp = fopen(path, "rb")) == NULL)
    return 0;
  ok = fread(id, 1, 4, fp) == 4 && (memcmp(id, "PK\003\004", 4) == 0 || memcmp(id, "PK\005\006", 4) == 0);
  fclose(fp);
  return ok;
}

int KSSZIP_list(const char *path, int (*func)(void *, const char *, uint32_t), void *context) {
  uint32_t size, pos, i;
  uint8_t *data;
  ENTRY *e;
  ZIP z;
  int r, n = 0;

  if ((data = read_plain(path, &size)) == NULL)
    return -1;
  if ((e = malloc(sizeof(ENTRY))) == NULL || !zip_init(&z, data, size)) {
    free(e);
    free(data);
    return -1;
  }
  pos = z.dir;
  for (i = 0; i < z.count && (r = zip_entry(&z, &pos, e)) >= 0; i++) {
    if (r == 0)
      continue;
    n++;
    if (func && func(context, e->name, e->size))
      break;
  }
  free(e);
  free(data);
  return n;
}

uint8_t *KSSZIP_read_file(const char *path, uint32_t *size, char *name) {
  const char *want = NULL;
  uint8_t *data, *out = NULL;
  uint32_t len;
  ENTRY *e;
  ZIP z;

  if ((data = read_plain(path, &len)) == NULL) {
    /* a virtual path? The archive is the part before one of the slashes */
    char *arc = malloc(strlen(path) + 1), *p;
    if (arc == NULL)
      return NULL;
    strcpy(arc, path);
    while (data == NULL && (p = strrchr(arc, '/')) != NULL && p != arc) {
      *p = '\0';
      want = path + (p - arc) + 1;
      if (KSSZIP_is_archive(arc))
        data = read_plain(arc, &len);
    }
    free(arc);
    if (data == NULL)
      return NULL;
  }

  if (want == NULL && !(len >= 4 && memcmp(data, "PK\003\004", 4) == 0)) { /* a plain file */
    if (name) {
      strncpy(name, base_name(path), KSSZIP_NAME_MAX - 1);
      name[KSSZIP_NAME_MAX - 1] = '\0';
    }
    *size = len;
    return data;
  }

  if ((e = malloc(sizeof(ENTRY))) != NULL && zip_init(&z, data, len) && zip_find(&z, want, e) &&
      (out = zip_extract(&z, e)) != NULL) {
    *size = e->size;
    if (name)
      strcpy(name, e->name);
  }
  free(e);
  free(data);
  return out;
}
