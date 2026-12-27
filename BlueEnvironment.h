/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>
#import "BlueBackends.h"

/*
 * An environment is a backend and, where it has several, one of its systems:
 * what a program of the guest belongs to, and what Blue runs one of at a
 * time.  It is recorded as the two keys below, and asked of a Blue that is
 * started with the arguments BlueEnvironmentArguments() gives, which leaves
 * the user's own choice as it is.
 */
extern NSString * const BlueEnvironmentBackend;   /* "BlueBackend" */
extern NSString * const BlueEnvironmentSystem;    /* "BlueSystem", may be "" */

/* The one "backend" is running. */
NSDictionary *BlueEnvironmentOf(id<BlueBackend> backend);
/* What it is called, as in Preferences. */
NSString *BlueEnvironmentTitle(NSDictionary *environment);
NSArray *BlueEnvironmentArguments(NSDictionary *environment);
/* Blue's own arguments without those of an environment or of a program to
   open, for starting another. */
NSArray *BlueEnvironmentStripped(NSArray *arguments);
