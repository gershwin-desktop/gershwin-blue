/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>

/* What to open in the guest in place of the host file at "path": the file
   itself, or, for host text the guest would show garbled, a copy in the
   guest's encoding and line ends whose changes are written back to "path".
   nil when the user was asked and chose not to open it here. */
NSString *BlueTextForGuest(NSString *path);
