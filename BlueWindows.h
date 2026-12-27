/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

/* Whether document windows get a Gershwin frame instead of the Mac's. */
extern NSString * const BlueNativeFramesDefault;

/* One Gershwin window for each window the Mac has on screen, in the Mac's
   order, at the Mac's place. */
@interface BlueWindows : NSObject
- (void) start;
- (void) stop;
/* Brings the windows of a program in front of everything, once the Mac has
   made it its front one. */
- (void) raiseProgram: (NSString *)name;
/* While the guest's screen is shown whole, there are none. */
@property (nonatomic) BOOL hidden;
@end

/* Turns the wheel's steps in "wheel" into scrolling of the guest window at
   "point" on the guest screen, taking what it uses. */
void BlueScrollAt(NSPoint point, CGFloat wheel[2]);

/* A press in a window makes the window manager raise the other undecorated
   windows of the same process, which here are the guest's: they would cover
   one of Blue's own and take the click.  This keeps "window" out of that. */
void BlueStandApart(NSWindow *window);

/* How many of them there are. */
NSUInteger BlueWindowsCount(void);
