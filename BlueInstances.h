/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

/*
 * Several environments at once.  Each is a Blue of its own, with its own
 * emulator, menus, Dock icons and clipboard watch, so that one stopping or
 * crashing leaves the others alone.  There is at most one per backend: its
 * folder, disks and drives must have one writer.
 */

/* Claims "backend" for this process, which keeps it until it ends.  NO when
   another Blue already has it. */
BOOL BlueInstanceClaim(NSString *backend);
/* The one claimed. */
NSString *BlueInstanceBackend(void);
/* Records which of its systems this one runs, for the others' menus. */
void BlueInstanceRunsSystem(NSString *backend, NSString *system);
/* Has the Blue that holds "backend" come forward, and open "path" there when
   not nil.  NO when none answers. */
BOOL BlueInstanceHandOver(NSString *backend, NSString *path);
/* Takes what is handed over to this one: a path to open, or nil just to come
   forward. */
void BlueInstanceListen(NSString *backend, void (^handler)(NSString *path));

/* Adds "Environments" to "menu" when more than one backend is built in:
   every system, the running ones ticked.  Choosing one brings it forward or
   starts it. */
void BlueInstancesAddMenu(NSMenu *menu);
/* Changes when that menu would. */
NSString *BlueInstancesState(void);
