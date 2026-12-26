/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>
#import "BlueBackends.h"

/* Which program each of the guest's windows belongs to, so that Gershwin
   shows that program's icon for it and takes its windows together. */

/* The name the desktop knows a program of the guest by. */
NSString *BlueIdentityName(const BlueEmuApp *app);

/* The program's icon, size pixels square, as 0xAARRGGBB; nil when it has
   none.  Small art is enlarged by whole pixels first, so that it stays
   crisp. */
NSData *BlueIdentityIcon(const BlueEmuApp *app, int size);

/* A window of the guest's, known by its window record and layer. */
void BlueIdentityWindow(NSWindow *window, uint32_t address, uint32_t layer);

/* The programs running now. */
void BlueIdentityApps(const BlueEmuApp *apps, int n);
