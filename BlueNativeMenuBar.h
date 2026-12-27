/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueMenuBar.h"

/* Mac OS's menus as GNUstep menus, which Menu.app shows. */
@interface BlueNativeMenuBar : NSObject <BlueMenuBar>
/* The target gets showPreferences: from Blue's own menu. */
- (instancetype) initWithPreferencesTarget: (id)target;
/* Has the menu built anew, after Blue's own items changed. */
- (void) refresh;
@end
