/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import <Foundation/Foundation.h>

/* Fetches whichever of the Mac OS ROM and disk are missing from a folder. */
@interface BlueDownload : NSObject
- (instancetype) initWithFolder: (NSString *)folder;
- (BOOL) needed;
/* The calls come on the main thread.  error is nil on success. */
- (void) start: (void (^)(NSString *status, double fraction))progress
          done: (void (^)(NSString *error))done;
- (void) stop;
@end
