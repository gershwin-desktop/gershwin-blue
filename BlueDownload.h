/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import <Foundation/Foundation.h>

/* Fetches whichever of a backend's files are missing from its folder. */
@interface BlueDownload : NSObject
/* "items" as -[BlueBackend downloads] returns them. */
- (instancetype) initWithFolder: (NSString *)folder items: (NSArray *)items;
- (BOOL) needed;
/* The calls come on the main thread.  error is nil on success. */
- (void) start: (void (^)(NSString *status, double fraction))progress
          done: (void (^)(NSString *error))done;
- (void) stop;
@end
