/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

/* Whether the environment can also be shown as a whole, in a window or full
   screen.  Off unless ticked in Preferences. */
extern NSString * const BlueViewModesDefault;
/* The view last chosen, one of the three below. */
extern NSString * const BlueViewDefault;

/* A window for each of the guest's, the guest's screen in one window, or that
   screen over all of the host's. */
extern NSString * const BlueViewSeparate;
extern NSString * const BlueViewWindow;
extern NSString * const BlueViewFullScreen;

/*
 * The guest's screen in a window of its own, which can fill the host's screen.
 * Full screen, a tab at the top edge opens a bar with the ways out.
 */
@interface BlueViews : NSObject
/* "leave" is called with the view asked for on the bar, by the keys or by
   closing the window.  Without separate windows that is not offered. */
- (instancetype) initWithSeparateWindows: (BOOL)separate
                                   leave: (void (^)(NSString *view))leave;
- (void) show: (BOOL)full;
- (void) close;
/* For a click on one of Blue's icons in the Dock: out of the Dock and in front. */
- (void) bringBack;
- (NSWindow *) window;
@end
