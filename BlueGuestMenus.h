/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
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

/* The same, or without an Application menu among "menus" (a system that runs
   one program at a time) the running program's name. */
NSString *BlueGuestAppName(NSArray *menus);

/*
 * Applications enable and check their items only as a menu is about to be used,
 * so what is read lags behind.  Say so after input or a change of application,
 * and ask often for the refresh: it waits until the Mac is at rest.
 */
void BlueGuestMenusStale(void);
void BlueGuestRefreshMenus(void);

/*
 * Choose an item in Mac OS.  "left" is that of the menu in the menu bar;
 * "path" leads from there to the item: one @[menu id, item number from 1] for
 * that menu and one for each submenu on the way.
 */
BOOL BlueGuestChooseItem(int left, NSArray *path);

/* Before System 4.1: no record of open menus is kept. */
BOOL BlueGuestOldMenus(void);

/* Then where the open menu is on the Mac's screen; NSZeroRect with none.  Only
   meaningful while the button is down. */
NSRect BlueGuestOldOpenMenu(void);
