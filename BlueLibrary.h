/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

#import "BlueMedia.h"

/* The names of the Mac's mounted disks, the startup disk first, and a way to
   have the Finder open one's window. */
NSArray *BlueLibraryVolumeNames(void);
void BlueLibraryOpenVolume(NSString *name);

/* The window that disks and CDs are chosen in. */
@interface BlueLibrary : NSObject
- (instancetype) initWithMedia: (BlueMedia *)media;
- (void) show;
@end
