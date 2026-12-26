/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

/* The running Mac OS, reached over SheepRazor's test channel (testctl). */

BOOL BlueGuestConnect(int port);
BOOL BlueGuestConnected(void);
NSString *BlueGuestCommand(NSString *line);
void BlueGuestMouse(int x, int y);
/* Moves the mouse there and presses its button. */
void BlueGuestPress(int x, int y);
NSData *BlueGuestPeek(uint32_t address, unsigned length);
/* A big-endian number of up to four bytes; 0 when it cannot be read. */
uint32_t BlueGuestRead(uint32_t address, unsigned length);

/* Part of the guest screen, in its coordinates, from a testctl shot. */
NSBitmapImageRep *BlueGuestCrop(NSData *bmp, NSRect rect);
