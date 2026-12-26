/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import <AppKit/AppKit.h>

/* One Gershwin window for each window the Mac has on screen, in the Mac's
   order, at the Mac's place. */
@interface BlueWindows : NSObject
- (void) start;
- (void) stop;
@end

/* How many of them there are. */
NSUInteger BlueWindowsCount(void);
