/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * The disks kept on this computer: what has been read of each disk of the web
 * archive stays in a sparse file in its backend's "media/cache".  This window
 * lists them, removes them, and downloads the rest of one.
 */

#import <AppKit/AppKit.h>

@interface BlueStorage : NSObject
/* "running" names the backend in use, whose drives may hold a disk. */
- (instancetype) initWithBackend: (NSString *)running;
- (void) show;
@end
