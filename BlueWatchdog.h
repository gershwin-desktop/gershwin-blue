/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>

/*
 * Notices a guest that has stopped answering: its programs no longer come for
 * events, so the emulator's heartbeat stands still.  Then asks whether to
 * wait or to force a restart.  Never restarts by itself, as a long piece of
 * work in the guest looks the same.
 */
@interface BlueWatchdog : NSObject
/* "quiet" says when silence is expected.  "restart" is what Force Restart
   does. */
- (instancetype) initWithQuietCheck: (BOOL (^)(void))quiet
                            restart: (void (^)(void))restart;
- (void) stop;
@end
