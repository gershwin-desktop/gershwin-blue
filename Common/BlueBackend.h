/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What a backend is to Blue.  A backend is a bundle, Name.backend, whose
 * principal class adopts this protocol and whose emulator is reached through
 * the table of calls in BlueEmu.h.  Blue knows nothing else about it, and one
 * Blue runs one backend at a time.
 */

#import <Foundation/Foundation.h>
#include "BlueEmu.h"

@protocol BlueBackend <NSObject>
/* What Preferences calls it. */
- (NSString *) name;
- (const BlueEmuAPI *) emulator;

/* Files it wants in its folder and can fetch: for each, "file" (its name
   there), "what" (to tell the user), "url", "sha256", "size" in bytes, and
   "member" when the download is an archive holding it. */
- (NSArray *) downloads;
/* What to ask before fetching them. */
- (NSString *) downloadQuestion;

/* Writes its settings into "folder" and starts the emulator, which shows
   "shared" as a volume.  "drives" are paths of removable drives for it to
   have besides its own disk (see BlueDiskGeneric.cpp).  nil, or why it could
   not. */
- (NSString *) startInFolder: (NSString *)folder shared: (NSString *)shared
                      drives: (NSArray *)drives screen: (NSSize)screen;
/* The guest has finished starting. */
- (BOOL) booted;
/* Asks the guest to shut down and waits a while for it to. */
- (void) shutDown;

@optional
/* It can draw its guest this many pixels each way for each of the guest's
   (BlueEmu.h's Density): the host pixels one takes, told before it is
   started. */
- (void) useDensity: (int)pixels;
/* Asks the guest to shut down and returns at once; its programs may still ask
   about unsaved work.  Without this, Blue quits through -shutDown alone. */
- (void) askToShutDown;
/* Its systems can read the file system of 400K floppies. */
- (BOOL) readsMFS;
/* The software library disk its systems need, when it is not "Infinite HD":
   "Infinite HD6" for System 6 and older.  Asked after -useSystem:. */
- (NSString *) infiniteHD;
/* Its guests are shown as one screen in a window, for systems whose windows
   and menus Blue cannot read.  -booted then only has to say when the screen
   is worth showing. */
- (BOOL) showsWholeScreen;
/* It gives its guest's windows but not their menus, so Blue keeps to a menu
   of its own. */
- (BOOL) ownMenusOnly;
/* It adds the "drives" it is given, so disks can be put into them.  Without
   this the library is not offered. */
- (BOOL) hasDrives;
/* How many of them it can use at a time, when not all. */
- (int) driveCount;
/* It attaches the disk images in Disks in its folder when it starts. */
- (BOOL) attachesDisksFolder;
/* It shows all of "/" as BlueReach.h allows, so may be given that to share.
   Without this it gets ~/Shared instead. */
- (BOOL) sharesRoot;
/* The names of the guest systems it can start, the default first.
   Preferences offers them when there are two or more. */
- (NSArray *) systems;
/* The chosen one, told once, before anything else is asked of it.  Each
   keeps its disk under a file name of its own, so that changing is safe. */
- (void) useSystem: (NSString *)system;
@end
