/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import <AppKit/AppKit.h>

/* One way of showing Mac OS's menus. */
@protocol BlueMenuBar <NSObject>
- (void) start;
- (void) stop;
@end
