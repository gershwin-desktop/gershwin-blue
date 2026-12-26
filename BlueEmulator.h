/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

/* The SheepRazor process that runs Mac OS out of a folder. */
@interface BlueEmulator : NSObject
- (instancetype) initWithFolder: (NSString *)folder;
/* nil, or why it could not be started. */
- (NSString *) start;
- (BOOL) running;
/* Mac OS has reached the Finder. */
- (BOOL) booted;
/* Asks Mac OS to shut down, and ends the process if it does not. */
- (void) stop;
@end
