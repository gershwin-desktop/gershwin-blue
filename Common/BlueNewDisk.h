/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * New, empty, formatted HFS disks, as files that emulators and the SD card
 * adapters that stand in for drives can use.  The files are sparse.
 *
 *   BlueNewFloppy800, BlueNewFloppy1440
 *       A raw floppy image.  Emulators and floppy emulators take it as it is.
 *   BlueNewVolume
 *       A bare HFS volume, for emulators (Basilisk II, SheepShaver, Mini
 *       vMac) and for the hard disk of a Floppy Emu.
 *   BlueNewSCSI
 *       An Apple partition map with one HFS partition, for SCSI card adapters
 *       (BlueSCSI, ZuluSCSI) and whatever else wants a whole drive.  It holds
 *       no SCSI driver, as the usual ones are Apple's.  Room for one is set
 *       aside, so that a real Mac's disk utility can put one in without
 *       erasing: until then the Mac ROM does not mount the drive, and
 *       Mac OS cannot start from it.
 *
 * None of them has boot blocks; installing a system writes them.
 */

#ifndef BLUE_NEW_DISK_H
#define BLUE_NEW_DISK_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum
{
  BlueNewFloppy800,
  BlueNewFloppy1440,
  BlueNewVolume,                /* bare HFS, for emulators */
  BlueNewSCSI                   /* partitioned, for SCSI simulators */
} BlueNewKind;

/* The limits of "bytes", the size of the whole file.  2 GB is the largest
   volume that systems before 7.5 take, and the largest a Floppy Emu takes. */
#define BlueNewDiskMinVolume (800LL * 1024)
#define BlueNewDiskMinSCSI (2LL * 1024 * 1024)
#define BlueNewDiskMax (2LL * 1024 * 1024 * 1024)

/* Writes the disk at "path" with its volume called "macName" (MacRoman, 1 to
   27 bytes, no colon).  "bytes" is rounded down to whole sectors, and not
   used for floppies.  A file that is there is never written over.  1 on
   success, else 0 with the reason in "error". */
int BlueNewDiskCreate(const char *path, BlueNewKind kind, long long bytes,
                      const char *macName, char *error, size_t errorLength);

/* A file name for such a disk, in UTF-8, fit for the FAT and exFAT of SD
   cards; the SCSI one is for SCSI ID 1.  Good until the next call. */
const char *BlueNewDiskSuggestedName(BlueNewKind kind, const char *macName);

#ifdef __cplusplus
}
#endif

#endif
