/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import <AppKit/AppKit.h>

/*
 * The keyboard, passed on to Mac OS.  Give it every NSKeyDown, NSKeyUp and
 * NSFlagsChanged event that a window of Blue's receives, including the key
 * downs that arrive as -performKeyEquivalent:.
 */
void BlueKeyboardEvent(NSEvent *event);

/* Lets go of every key held in Mac OS.  Also done on its own when Blue stops
   being the active application. */
void BlueKeyboardReleaseAll(void);
