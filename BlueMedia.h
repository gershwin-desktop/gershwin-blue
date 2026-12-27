/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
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
/* The software library disk's name at the site, without ".dsk": "Infinite HD"
   unless a backend's systems need another, set before it is inserted. */
@property (copy) NSString *infiniteHD;
/* How many removable drives there are, set before -drives is first asked. */
@property int driveCount;
/* "folder" is the backend's, "reads" whether its systems know 400K floppies'
   file system.  Every drive starts empty. */
- (instancetype) initWithFolder: (NSString *)folder readsMFS: (BOOL)reads;
- (NSArray *) drives;
/* The folder of the disk caches. */
- (NSString *) caches;

/* The CDs and floppies on offer, as dictionaries with "title" and
   "category", from the copy on this computer if there is one.  Calls back on the main thread; nil and why when it could not. */
/* Has the next -catalog: ask the site again. */
- (void) reloadCatalog;
- (void) catalog: (void (^)(NSArray *items, NSString *error))done;
/* Puts a disk image on this computer, described by keys for BlueDisk.h
   ("kind file"), into an empty drive; nil, or why it could not. */
- (NSString *) insertImage: (NSDictionary *)keys;
/* The drive's file that image is in, nil when it is in none. */
- (NSString *) driveHoldingImage: (NSString *)path;
- (BOOL) readsMFS;
/* Puts one of those into an empty drive; nil, or why it could not. */
- (NSString *) insert: (NSDictionary *)item;
/* The drive's file that one of those, or with nil the software library disk,
   is in; nil when it is in none. */
- (NSString *) driveHolding: (NSDictionary *)item;

/* Puts the software library disk into a drive, unless it is in one already.
   Calls back on the main thread; nil, or why it could not. */
- (void) insertInfiniteHD: (void (^)(NSString *error))done;
/* The same, waiting for it: for before the guest starts. */
- (NSString *) insertInfiniteHDNow;
@end
