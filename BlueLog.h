/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>

/* Sends what Blue and its emulator write to "Blue.log" in "folder", keeping
   the run before as "Blue (previous).log".  Not from a terminal, where it is
   seen as it is. */
void BlueLogStart(NSString *folder);
/* Opens this run's log, or the one before when this run has none. */
void BlueLogShow(void);
