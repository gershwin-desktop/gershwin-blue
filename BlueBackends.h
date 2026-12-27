/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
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
/*
 * Every system that can be started, with each backend that can start it:
 * dictionaries with "title" (the system and its version), "backend", "runsOn"
 * (the processor and emulator, to show) and, where the backend has several,
 * "system".  Those of one title follow each other, the default first.  What
 * identifies one is the pair of "backend" and "system".
 */
NSArray *BlueStartupSystems(void);
/* Makes it the one that the next start of Blue uses. */
void BlueChooseStartupSystem(NSDictionary *system);
/* The systems it offers, and the chosen one; empty and nil when it has
   nothing to choose. */
NSArray *BlueBackendSystems(id<BlueBackend> backend);
NSString *BlueBackendSystem(id<BlueBackend> backend);
/* Loads the chosen one, or the first there is; nil when none will load. */
id<BlueBackend> BlueBackendLoad(void);
