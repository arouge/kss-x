/*
 * kss_zip.h - read files inside a .zip, in memory: nothing is written to disk.
 *
 * A file in an archive has a virtual path: the path of the zip, a slash, the name in the zip.
 *   /Music/Goemon.zip/Goemon.kss
 * Names are UTF-8. Needs zlib (libz.tbd in Xcode).
 */
#ifndef _KSS_ZIP_H_
#define _KSS_ZIP_H_

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* 1 if the path is an existing zip file. */
int KSSZIP_is_archive(const char *path);

/* Call func for each file of the archive, in the order of the zip. Folders and Mac side files are skipped.
   A non-zero answer of func stops the list. Returns the number of files seen, -1 if this is not a readable zip. */
int KSSZIP_list(const char *path, int (*func)(void *context, const char *name, uint32_t size), void *context);

/* Read a whole file, plain or virtual. NULL on failure. The caller frees the buffer.
   If the path is the zip itself, the first music file it contains is read.
   name (may be NULL, at least KSSZIP_NAME_MAX bytes) receives the name of the file that was read. */
#define KSSZIP_NAME_MAX 1024
uint8_t *KSSZIP_read_file(const char *path, uint32_t *size, char *name);

#ifdef __cplusplus
}
#endif
#endif
