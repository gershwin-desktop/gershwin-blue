/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

#import "BlueDownload.h"
#import "BlueStartup.h"

/*
 * Gets a backend's files in place, in the startup window: asks before
 * downloading, looks for free space, and offers to try again when something
 * goes wrong.  "ready" is called once all is there.
 */
void BlueSetUp(BlueDownload *download, BlueStartup *window, NSString *question,
               void (^ready)(void));
