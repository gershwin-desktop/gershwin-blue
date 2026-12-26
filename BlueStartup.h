/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import <AppKit/AppKit.h>

/* The window shown while Mac OS is fetched and started. */
@interface BlueStartup : NSObject
- (instancetype) initWithTarget: (id)target stop: (SEL)stop;
- (void) show: (NSString *)status fraction: (double)fraction;
- (void) close;
@end
