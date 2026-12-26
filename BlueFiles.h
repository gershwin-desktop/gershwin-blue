/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import <AppKit/AppKit.h>

/* The host folder that the environment shows as a volume, made if missing.
   The "BlueSharedFolder" default overrides it; the emulator's "extfs"
   setting must name the same folder. */
NSString *BlueFilesSharedFolder(void);

/* Opens a program, document or folder in the environment.  Something from
   outside the shared folder is copied into it first, with its resource fork
   and Finder information.  The request waits while the guest is still
   starting.  NO when there is nothing to open or it cannot be copied. */
BOOL BlueFilesOpen(NSString *hostPath);

/* Dropping files on a view that shows the guest: register it for
   BlueFilesDragTypes() and put BLUE_FILES_DROP_METHODS in its class. */
NSArray *BlueFilesDragTypes(void);
NSDragOperation BlueFilesDragOperation(id<NSDraggingInfo> info);
BOOL BlueFilesPerformDrop(id<NSDraggingInfo> info);

#define BLUE_FILES_DROP_METHODS                                           \
  - (NSDragOperation) draggingEntered: (id<NSDraggingInfo>)info           \
  { return BlueFilesDragOperation(info); }                                \
  - (NSDragOperation) draggingUpdated: (id<NSDraggingInfo>)info           \
  { return BlueFilesDragOperation(info); }                                \
  - (BOOL) prepareForDragOperation: (id<NSDraggingInfo>)info              \
  { return YES; }                                                         \
  - (BOOL) performDragOperation: (id<NSDraggingInfo>)info                 \
  { return BlueFilesPerformDrop(info); }
