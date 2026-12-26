/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

#import "BlueDownload.h"

/* What the user wants after the environment stopped by itself. */
typedef enum
{
  BlueRecoveryQuit,
  BlueRecoveryRestart,
  BlueRecoveryReset           /* restart with a fresh system disk */
} BlueRecoveryChoice;

/* Says that it stopped, and asks what now. */
BlueRecoveryChoice BlueRecoveryAsk(BOOL whileStarting, BlueDownload *files);
/* Asks whether the system disk is really to be replaced. */
BOOL BlueRecoveryConfirmReset(BlueDownload *files);
/* The next start replaces the system disk. */
void BlueRecoveryWantReset(void);
/* Whether that was asked for; it is forgotten by asking. */
BOOL BlueRecoveryTakeReset(void);
