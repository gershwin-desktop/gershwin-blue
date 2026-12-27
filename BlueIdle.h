/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>

/* "Pause when not in use", on unless switched off. */
extern NSString * const BluePauseDefault;

/*
 * Stops the guest from using the processor once Blue has been in the
 * background for five minutes (the "BluePauseAfterSeconds" default).  Using
 * Blue again wakes it.
 */
@interface BlueIdle : NSObject
/* "busy" says whether the guest is to run although Blue is in the
   background: shown whole on screen, or shutting down. */
- (instancetype) initWithBusyCheck: (BOOL (^)(void))busy;
/* Something is about to be asked of the guest. */
- (void) wake;
/* Whether the guest is suspended now. */
- (BOOL) paused;
- (BOOL) paused;
- (void) stop;
@end
