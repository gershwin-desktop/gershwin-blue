/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import "BlueBackend.h"

/* The "BlueBackend" default: the name of the bundle to run. */
extern NSString * const BlueBackendDefault;

/* The calls into the running backend's emulator. */
extern const BlueEmuAPI *blueEmu;

/* The names of the bundles built into this Blue. */
NSArray *BlueBackendNames(void);
/* The default holding the system chosen for a backend. */
NSString *BlueSystemDefault(id<BlueBackend> backend);
/* The systems it offers, and the chosen one; empty and nil when it has
   nothing to choose. */
NSArray *BlueBackendSystems(id<BlueBackend> backend);
NSString *BlueBackendSystem(id<BlueBackend> backend);
/* Loads the chosen one, or the first there is; nil when none will load. */
id<BlueBackend> BlueBackendLoad(void);
