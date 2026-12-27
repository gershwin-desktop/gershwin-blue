/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Disk images on this computer: one opened in the environment goes into one of
 * the removable drives and its window opens; new, empty ones can be made.  An
 * image is never changed unless the person allowed it, which is remembered for
 * that file, or Blue made it.
 */

#import <AppKit/AppKit.h>

#import "BlueMedia.h"

/* The drives to use, nil for a backend that has none; "folder" is the
   backend's, and "attaches" says that it takes what is in <folder>/Disks when
   it starts. */
void BlueDiskImagesUse(BlueMedia *media, NSString *folder, BOOL attaches);
/* Asks for an image to open, and for a new disk to make. */
void BlueDiskImagesChoose(void);
void BlueDiskImagesNew(void);
/* What BlueFilesOpen() is to make of "path": 1 it is in a drive (or an alert
   has said why not), 0 it is not a disk image and is opened as a file. */
int BlueDiskImagesOpen(NSString *path);
/* Appends "Open Disk Image...", "New Disk..." and, for the images that are in,
   "Eject" to Blue's menu. */
void BlueDiskImagesMenu(NSMenu *menu);
