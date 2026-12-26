/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>

/*
 * The scroll wheel for guest systems that know of none: the arrows of the
 * window's own scroll bar are clicked.
 */

/* "window" is the guest's WindowRecord, "content" its content on the guest
   screen and "pointer" where the pointer is there.  "lines" are positive up or
   left.  NO when the window has no scroll bar for it. */
BOOL BlueScroll(uint32_t window, NSRect content, NSPoint pointer,
                BOOL sideways, int lines);
