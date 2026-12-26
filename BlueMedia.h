/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * The disks and CDs of Infinite Mac's web archive, put into the environment's
 * removable drives.  Nothing is fetched whole: the emulator reads what the
 * guest asks for (Common/BlueDisk.h).
 */

#import <Foundation/Foundation.h>

/* Whether the software library disk is in a drive at every start. */
extern NSString * const BlueInfiniteHDDefault;

@interface BlueMedia : NSObject
/* "folder" is the backend's, "reads" whether its systems know 400K floppies'
   file system.  Every drive starts empty. */
- (instancetype) initWithFolder: (NSString *)folder readsMFS: (BOOL)reads;
- (NSArray *) drives;

/* The CDs and floppies on offer, as dictionaries with "title" and
   "category", from the copy on this computer if it is less than a day old.
   Calls back on the main thread; nil and why when it could not. */
- (void) catalog: (void (^)(NSArray *items, NSString *error))done;
/* Puts one of those into an empty drive. */
- (NSString *) insert: (NSDictionary *)item;

/* Puts the software library disk into a drive, unless it is in one already.
   Calls back on the main thread; nil, or why it could not. */
- (void) insertInfiniteHD: (void (^)(NSString *error))done;
/* The same, waiting for it: for before the guest starts. */
- (NSString *) insertInfiniteHDNow;
@end
