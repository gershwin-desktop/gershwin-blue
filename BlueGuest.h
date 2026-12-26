/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import <AppKit/AppKit.h>

/* The running Mac OS, as the emulator built into Blue shows it. */

/* Moves the mouse there and presses its button. */
void BlueGuestPress(int x, int y);
/* Where the host's pointer is, in the Mac's coordinates. */
NSPoint BlueGuestPointer(void);
NSData *BlueGuestPeek(uint32_t address, unsigned length);
/* A big-endian number of up to four bytes; 0 when it cannot be read. */
uint32_t BlueGuestRead(uint32_t address, unsigned length);

/* Part of the guest screen, in its coordinates. */
NSBitmapImageRep *BlueGuestCrop(NSRect rect);
/* An image of w x h pixels as the emulator publishes them (0xAARRGGBB). */
NSBitmapImageRep *BlueGuestImage(const uint32_t *pixels, int w, int h);
