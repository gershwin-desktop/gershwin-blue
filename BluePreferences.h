/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import <AppKit/AppKit.h>
#import "BlueBackend.h"

/* The values of the "BlueMenuBar" default. */
extern NSString * const BlueMenuBarMacOS;    /* "overlay" */
extern NSString * const BlueMenuBarGershwin; /* "native" */

@protocol BluePreferencesDelegate <NSObject>
- (void) useMenuBar: (NSString *)kind;
- (void) showScreen;
- (void) showLibrary: (id)sender;
- (BOOL) hasDrives;
- (BOOL) wholeScreen;
- (id<BlueBackend>) backend;
@end

@interface BluePreferences : NSObject
@property (weak) id<BluePreferencesDelegate> delegate;
- (void) show: (NSString *)kind;
@end
