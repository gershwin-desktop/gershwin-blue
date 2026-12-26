/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>

/*
 * The front process's menus: for each, "id", "left" (its title's left edge),
 * "title", "enabled" and "items" ("title", "enabled", "key").
 */
NSArray *BlueGuestReadMenus(void);

/* Choose item number "item" (from 1) of a menu in Mac OS. */
BOOL BlueGuestChooseItem(int menuID, int left, int item);
