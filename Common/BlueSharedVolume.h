/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A host folder as a disk, for emulators that cannot show the folder itself.
 *
 * BlueSharedVolumeCreate() writes an HFS volume holding what is in the folder,
 * and beside it, as "image.list", what it put there.  After the guest has let
 * go of the volume, BlueSharedVolumeCopyBack() brings what changed on it back
 * to the folder.  It is a snapshot: the guest does not see what changes on the
 * host until the volume is made again.
 *
 * A host file that changed in the meantime is never written over: the guest's
 * version is put beside it, named "(from Mac)".  What the guest threw away is
 * moved to the trash folder, never removed, and only when the guest unmounted
 * the volume properly.
 *
 * Resource forks and Finder information are kept as for the other emulators
 * (see BlueFiles.m), names as BlueMacName.h says.
 */

#ifndef BLUE_SHARED_VOLUME_H
#define BLUE_SHARED_VOLUME_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct
{
  int copied;                   /* new or changed on the host */
  int conflicts;                /* of those, put beside a changed file */
  int removed;                  /* moved to the trash folder */
  int failed;                   /* could not be brought back */
} BlueSharedResult;

/* Writes the volume "name" (MacRoman) with what is in "folder", and "spare"
   bytes free.  Hidden files, links to folders and what does not fit (2 GB,
   20000 items) are left out.  The number left out, or -1 when the volume
   could not be made. */
int BlueSharedVolumeCreate(const char *folder, const char *image,
                           const char *name, long long spare);

/* Brings the changes on "image" back to the folder it was made from, then
   removes it and its list.  Does nothing when there is no list.  0 when
   something could not be brought back; both are then kept, renamed to end in
   ".unsaved". */
int BlueSharedVolumeCopyBack(const char *image, const char *trash,
                             BlueSharedResult *result);

#ifdef __cplusplus
}
#endif

#endif
