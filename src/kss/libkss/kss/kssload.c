#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "kss.h"
#include "kss_zip.h"

/* fn: a music file, a .zip (its first music file is taken), or a file in a zip: "/path/file.zip/name.kss" */
KSS *KSS_load_file(char *fn) {
  char name[KSSZIP_NAME_MAX];
  uint32_t length = 0;
  uint8_t *buf = KSSZIP_read_file(fn, &length, name);
  KSS *kss;

  if (buf == NULL) {
    /* same name with the .KSS extension */
    char *p = malloc(strlen(fn) + 5), *dot, *slash;
    if (p == NULL)
      return NULL;
    strcpy(p, fn);
    dot = strrchr(p, '.');
    slash = strrchr(p, '/');
    if (dot && (!slash || dot > slash))
      *dot = '\0';
    strcat(p, ".KSS");
    buf = KSSZIP_read_file(p, &length, name);
    free(p);
    if (buf == NULL)
      return NULL;
  }

  /* the name tells .MBM files apart */
  kss = KSS_bin2kss(buf, length, name);
  free(buf);
  return kss;
}
