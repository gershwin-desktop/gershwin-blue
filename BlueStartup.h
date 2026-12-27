/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

/* The window shown while the system is fetched and started. */
@interface BlueStartup : NSObject
- (instancetype) initWithTarget: (id)target stop: (SEL)stop;
/* A negative fraction: how long it will take is not known. */
- (void) show: (NSString *)status fraction: (double)fraction;
- (void) close;
/* Asks before going on: "button" calls "then", the other button stops. */
- (void) ask: (NSString *)title detail: (NSString *)detail
      button: (NSString *)button then: (void (^)(void))then;
@end
