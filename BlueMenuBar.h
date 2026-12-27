/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

/* One way of showing Mac OS's menus. */
@protocol BlueMenuBar <NSObject>
- (void) start;
- (void) stop;
@optional
/* Off the screen, though still in charge. */
- (void) setHidden: (BOOL)hidden;
@end
