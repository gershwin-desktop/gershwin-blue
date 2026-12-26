/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import "BlueMenuBar.h"

/* Mac OS's menus as GNUstep menus, which Menu.app shows. */
@interface BlueNativeMenuBar : NSObject <BlueMenuBar>
/* The target gets showPreferences: from Blue's own menu. */
- (instancetype) initWithPreferencesTarget: (id)target;
@end
