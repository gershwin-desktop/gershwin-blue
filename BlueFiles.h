/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

/* The host folder that the environment shows as a volume: "/", of which it
   sees what Common/BlueReach.h allows, unless the "BlueSharedFolder" default
   names another.  A backend that cannot keep to that (BlueFilesAllowRoot()
   not called with YES) has ~/Shared in place of "/".  The emulator's "extfs" setting must name the same folder,
   and BlueFilesVolumeName() is what the volume is called. */
NSString *BlueFilesSharedFolder(void);
NSString *BlueFilesVolumeName(void);
void BlueFilesAllowRoot(BOOL allow);
/* Where files for the environment are put when they have no place of their
   own: the shared folder, or ~/Shared when that is "/". */
NSString *BlueFilesImportFolder(void);

/* Opens a program, document or folder in the environment.  Something from
   outside the shared folder is copied into it first, with its resource fork
   and Finder information.  The request waits while the guest is still
   starting.  NO when there is nothing to open or it cannot be copied. */
BOOL BlueFilesOpen(NSString *hostPath);

/* The same, with a program that runs in the guest, by its number
   (BlueEmuApp's "id"). */
BOOL BlueFilesOpenWith(NSString *hostPath, uint64_t program);

/* What the guest calls "hostPath", which it must be able to see; nil when
   it cannot.  The folder of a file to be made there is enough. */
NSString *BlueFilesMacPath(NSString *hostPath);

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
