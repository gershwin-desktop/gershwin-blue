/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What a file on this computer is as a disk, told from its contents and never
 * from its name, and the unpacking of those that cannot be used as they are.
 * Needs zlib (-lz); with -DBLUE_WITH_BZIP2 and -lbz2 it also takes bzip2
 * packed .dmg files.
 */

#ifndef BLUE_DISK_FORMAT_H
#define BLUE_DISK_FORMAT_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct
{
  char what[64];       /* "Hard disk", "CD", "1.4 MB floppy", ... */
  long long offset;    /* of the disk inside the file */
  long long length;    /* 0 for the whole file */
  int sector;          /* 2352 for a raw CD, else 0 */
  int mfs;             /* the file system of the first floppies */
  int writable;        /* writing in place is safe */
  int cd;              /* a CD or DVD */
} BlueImageInfo;

/* 1 usable in place (the keys of BlueDisk.h come from "info"), 2 needs
   BlueImageUnpack first, 0 not a disk image that can be used.  With 0, "what"
   says why for a disk image of a kind that is not handled, and is empty for
   any other file.  With 2, "offset" and "length" are 0 and "what", "mfs" and
   "cd" tell what is inside, as far as that is known before unpacking. */
int BlueImageProbe(const char *path, BlueImageInfo *info);

/* Writes the disk in "path" to "out" as a plain image, which may be probed in
   turn.  1 when done; 0 with the reason in "error", and "out" left as it was.
   Takes as long as the image is large: call it off the main thread. */
int BlueImageUnpack(const char *path, const char *out, char *error,
                    size_t errorLength);

/* Whether someone has the image open (BlueDisk.cpp locks it) so that it cannot
   be opened now, for writing or for reading only. */
int BlueImageInUse(const char *path, int forWriting);

#ifdef __cplusplus
}
#endif

#endif
