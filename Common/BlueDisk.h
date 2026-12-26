/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * A disk that is on a web server and is fetched piece by piece as it is read.
 * It is described by a text file of "key value" lines:
 *
 *   kind      chunks (files named by their hashes), ranges (one file) or
 *             pieces (one file, served as url/start-end.chunk)
 *   url       the folder of the chunks, or the file
 *   size      bytes
 *   chunksize bytes per piece
 *   manifest  for chunks: a file with one hash per line, "-" for all zeros
 *   cache     where the fetched pieces go, without suffix
 *   writable  1 to keep what the guest writes, in the cache
 *   sector    2352 for a raw CD image, whose data is then picked out
 *   offset    where in the (picked out) data the disk starts
 *   length    how long it is
 */

#ifndef BLUE_DISK_H
#define BLUE_DISK_H

#include <stddef.h>

typedef struct BlueDisk BlueDisk;

/* NULL when the description cannot be used. */
BlueDisk *BlueDiskOpen(const char *description);
void BlueDiskClose(BlueDisk *disk);
long long BlueDiskSize(BlueDisk *disk);
int BlueDiskWritable(BlueDisk *disk);
/* The number of bytes read or written; fewer than asked when the server
   cannot be reached. */
size_t BlueDiskRead(BlueDisk *disk, void *to, long long offset, size_t length);
size_t BlueDiskWrite(BlueDisk *disk, const void *from, long long offset,
                     size_t length);

#endif
