/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

@class BlueWindows;

/* Posted when the Dock asks for a program of another environment than the one
   running: "environment" (BlueEnvironment.h) and "path" in the user info. */
extern NSString * const BlueStandInsSwitch;
/* Posted before the guest is asked for anything: it may be suspended. */
extern NSString * const BlueStandInsUsed;

/* Shows each program running in the guest in the Dock, with its own icon. */
@interface BlueStandIns : NSObject
- (instancetype) initWithWindows: (BlueWindows *)windows
                     environment: (NSDictionary *)environment;
/* Opens the program at "path" in the guest and brings it forward. */
- (void) open: (NSString *)path;
- (void) start;
- (void) stop;
@end
