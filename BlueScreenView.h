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
/* Where the pointer is, in the view.  GNUstep cannot say for a window the
   window manager has made full screen, so the X server is asked. */
- (NSPoint) pointer;
@end
