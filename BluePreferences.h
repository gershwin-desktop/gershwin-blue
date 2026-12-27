/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>
#import "BlueBackend.h"

/* The two menu bars, as the defaults store them. */
extern NSString * const BlueMenuBarMacOS;    /* "overlay" */
extern NSString * const BlueMenuBarGershwin; /* "native" */

/* Whether the start of the guest is not to be heard; unless turned off. */
BOOL BlueSuppressesBootChime(void);

/*
 * A pop-up button for Blue's floating windows.  The window manager can keep a
 * floating window above the list, so the window is an ordinary one while the
 * list is opened.
 */
@interface BluePopUp : NSPopUpButton
@end

@protocol BluePreferencesDelegate <NSObject>
- (void) useMenuBar: (NSString *)kind;
- (void) showScreen;
- (void) showLibrary: (id)sender;
- (BOOL) hasDrives;
- (BOOL) wholeScreen;
- (id<BlueBackend>) backend;
/* The view chosen, and choosing one; the setting that offers them has
   changed. */
- (NSString *) view;
- (void) useView: (NSString *)view;
- (void) viewModesChanged;
/* The environment has not been started, and only -start does. */
- (BOOL) waiting;
- (void) start;
/* Where the backend keeps its files. */
- (NSString *) folder;
/* Replaces the system disk, starting Blue again. */
- (void) resetDisk;
@end

@interface BluePreferences : NSObject
@property (weak) id<BluePreferencesDelegate> delegate;
/* The menu bar was switched, from here or elsewhere. */
- (void) showingMenuBar: (NSString *)kind;
- (void) show: (NSString *)kind;
/* The view was switched, from here or elsewhere. */
- (void) showingView: (NSString *)view;
/* Closes it; the next -show: builds it anew. */
- (void) close;
@end
