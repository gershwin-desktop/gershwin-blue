/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

@class BlueWindows;

/* Shows each program running in the guest in the Dock, with its own icon. */
@interface BlueStandIns : NSObject
- (instancetype) initWithWindows: (BlueWindows *)windows;
- (void) start;
- (void) stop;
@end
