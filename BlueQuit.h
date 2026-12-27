/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>

@class BlueWindows;

/*
 * Quits the guest's programs one after another, each in front so that what it
 * asks about unsaved work is seen, then does "then".  Shutting down while
 * they are still open would answer their dialogs blindly.  A program that
 * stays, because the user cancelled, holds up the rest: asking again starts
 * over.  An emulator that cannot say what runs gets "then" at once.
 */
@interface BlueQuit : NSObject
- (instancetype) initWithWindows: (BlueWindows *)windows;
- (void) start: (void (^)(void))then;
- (void) stop;
@end
