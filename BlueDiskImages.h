/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A disk image on this computer, opened in the environment: it goes into one
 * of the removable drives, read-only, and its window opens.
 */

#import <AppKit/AppKit.h>

#import "BlueMedia.h"

/* The drives to use; nil for a backend that has none. */
void BlueDiskImagesUse(BlueMedia *media);
/* What BlueFilesOpen() is to make of "path": 1 it is in a drive (or an alert
   has said why not), 0 it is not a disk image and is opened as a file. */
int BlueDiskImagesOpen(NSString *path);
/* Appends "Eject" for the images that are in, if any, to Blue's menu. */
void BlueDiskImagesMenu(NSMenu *menu);
