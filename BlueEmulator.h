/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import <AppKit/AppKit.h>

/* The emulator built into Blue, running Mac OS out of a folder. */
@interface BlueEmulator : NSObject
- (instancetype) initWithFolder: (NSString *)folder;
/* nil, or why it could not be started. */
- (NSString *) start;
- (BOOL) running;
/* Mac OS has reached the Finder. */
- (BOOL) booted;
/* Asks Mac OS to shut down, and waits a while for it to. */
- (void) stop;
@end
