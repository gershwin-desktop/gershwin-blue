/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Software collections on archive.org.  A disk image there is read in pieces
 * as the guest asks for them, like the rest of the library.  A compressed
 * archive cannot be: it is downloaded whole, and only when asked for.
 *
 * Items are mutable dictionaries with "title" and "category", and a "type":
 *   item   one upload, such as a CD, whose disk file is yet to be chosen
 *   set    one upload of many files, to be listed
 *   file   one of those
 */

#import <Foundation/Foundation.h>

enum { BlueShareware = 1, BlueGarden = 2 };

@interface BlueCollections : NSObject
/* "folder" keeps the lists, so that the web is asked only once. */
- (instancetype) initWithFolder: (NSString *)folder;
/* Has the next list asked for come from the web again. */
- (void) reload;
/* The uploads of a collection.  Every "done" is called on the main thread,
   with nil and why when it could not. */
- (void) list: (int)collection
         done: (void (^)(NSArray *items, NSString *error))done;
- (void) filesOf: (NSDictionary *)set
            done: (void (^)(NSArray *items, NSString *error))done;

/* Looks up what an item or file is, without fetching it: adds "url", "size",
   "md5" and "whole", which is YES when it has to be downloaded whole. */
- (void) look: (NSMutableDictionary *)item
         done: (void (^)(NSString *error))done;

/* Makes disks for BlueMedia's -insert: out of a looked up item, downloading
   and unpacking it if it is "whole".  What is no disk goes into "shared", and
   "note" then says so.  "caches" is the folder of the disk caches. */
- (void) disks: (NSMutableDictionary *)item
        caches: (NSString *)caches
        shared: (NSString *)shared
          done: (void (^)(NSArray *disks, NSString *note,
                          NSString *error))done;

/* The disks of a looked up item that are already here, so that nothing has to
   be fetched; nil when they are not. */
- (NSDictionary *) kept: (NSDictionary *)item
                 caches: (NSString *)caches
                 shared: (NSString *)shared;

/* How far a whole download has come, and ending it. */
- (long long) received;
- (void) stop;
@end
