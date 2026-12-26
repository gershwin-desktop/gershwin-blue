/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import <AppKit/AppKit.h>

#import "BlueMedia.h"

/* The window that disks and CDs are chosen in. */
@interface BlueLibrary : NSObject
- (instancetype) initWithMedia: (BlueMedia *)media;
- (void) show;
@end
