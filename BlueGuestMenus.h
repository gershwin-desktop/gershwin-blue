/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import <Foundation/Foundation.h>

/*
 * The front process's menus: for each, "id", "left" (its title's left edge),
 * "title", "enabled" and "items" ("title", "enabled", "key", and "checked" when
 * it has a check mark).  An item with a submenu also has "submenu": "id",
 * "title", "enabled" and "items" of the same kind.
 *
 * nil or empty when they cannot be read just now: Mac OS keeps them per
 * process, so ask often.
 */
NSArray *BlueGuestReadMenus(void);

/* The front application's name, from the Application menu among "menus";
   nil when there is none. */
NSString *BlueGuestFrontName(NSArray *menus);

/*
 * Choose an item in Mac OS.  "left" is that of the menu in the menu bar;
 * "path" leads from there to the item: one @[menu id, item number from 1] for
 * that menu and one for each submenu on the way.
 */
BOOL BlueGuestChooseItem(int left, NSArray *path);
