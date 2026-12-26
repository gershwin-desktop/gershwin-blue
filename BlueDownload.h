/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>

/*
 * Fetches whichever of a backend's files are missing from its folder.  What
 * came for a system disk is kept beside it as "name.original", so that the
 * disk can be made again without the network.  A download that was stopped
 * goes on where it was.
 */
@interface BlueDownload : NSObject
/* "items" as -[BlueBackend downloads] returns them. */
- (instancetype) initWithFolder: (NSString *)folder items: (NSArray *)items;
- (BOOL) needed;
/* What is still to come from the network; 0 when all that is missing can be
   made from what is kept here. */
- (unsigned long long) bytesToFetch;
/* nil, or that there is too little free space for what is missing. */
- (NSString *) spaceProblem;
/* There is a system disk that -resetDisks would replace. */
- (BOOL) hasDisks;
/* The system disks can be made anew without downloading. */
- (BOOL) canRestore;
/* Moves the system disks to the Trash, so that fresh ones are made. */
- (void) resetDisks;
/* The calls come on the main thread.  error is nil on success. */
- (void) start: (void (^)(NSString *status, double fraction))progress
          done: (void (^)(NSString *error))done;
- (void) stop;
@end
