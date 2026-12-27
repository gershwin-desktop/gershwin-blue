/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * AppleTalk between emulators, without administrator rights.  The NAT the
 * guest reaches the internet through carries only IP, so AppleTalk's frames
 * go beside it, each as the payload of a UDP datagram on the local network.
 * That is what Basilisk II's "udptunnel" speaks, so it can join in too.
 * Nothing but AppleTalk goes out or is taken in.
 */

#ifndef BLUE_APPLETALK_H
#define BLUE_APPLETALK_H

#include <stdint.h>

/* Opens the tunnel and puts the guest's Ethernet address into "address",
   which other machines must not share.  Returns the socket, to be waited
   on, or -1, leaving "address" as it was. */
int BlueAppleTalkOpen(uint8_t address[6]);

/* Takes a frame the guest sends; true when it was AppleTalk, which is then
   dealt with. */
bool BlueAppleTalkSend(const uint8_t *frame, int length);

/* The next frame for the guest, or 0 when none is waiting. */
int BlueAppleTalkReceive(uint8_t *frame, int size);

#endif
