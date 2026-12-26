/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

/* The whole Mac screen, scaled to the view, taking clicks. */
@interface BlueScreenView : NSView
- (void) start;
- (void) stop;
@end
