/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

/*
 * What the pointer does over guest windows besides clicking: the guest hears
 * where it is, its shape is the guest's, and the menus the guest opens under
 * it (contextual menus, pop-ups) show as windows of their own.
 */

/* Called 30 times a second.  "over" is where on the guest screen the pointer
   is when it is over a guest window, else (-1, -1). */
void BluePointerTick(NSPoint over);
void BluePointerStop(void);
/* The shape alone, for the guest's screen shown whole. */
void BluePointerShape(BOOL over);
