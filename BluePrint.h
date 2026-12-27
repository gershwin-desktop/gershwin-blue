/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Printing.  The environment's printer is a PostScript printer on the network
 * at the host's alias, which the emulator passes to a socket here (the slirp
 * patch).  A job goes to the default printer of the system's print service,
 * or, when there is none or "BluePrintToPDF" is set, becomes a PDF in
 * Documents.
 */

#import <Foundation/Foundation.h>

#import "BlueBackend.h"

/* Listens for jobs.  Call before the emulator starts. */
void BluePrintStart(void);
/* Once the guest is up: gives it the printer, over two starts, unless that
   has been done for this system disk.  "folder" is the backend's. */
void BluePrintSetUp(NSString *folder, id<BlueBackend> backend);
