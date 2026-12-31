/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

/* The running Mac OS, as the emulator built into Blue shows it. */

/* The preferences: follow GSScaleFactor (on by default), and then only by
   whole multiples (on by default). */
extern NSString * const BlueUseScaleDefault;
extern NSString * const BlueWholeScaleDefault;

/* GSScaleFactor: how many host pixels one point takes each way. */
CGFloat BlueHostScale(void);
/* How many host pixels one Mac pixel takes each way, as the preferences had
   it when Blue started: the Mac's screen is sized for it then. */
CGFloat BlueScale(void);
/* How many pixels each way the emulator's pictures have for each of the
   Mac's: 1, or more when it draws finer than the Mac sees.  The pictures
   below are given in the Mac's coordinates; their pixels are the fine
   ones. */
int BlueGuestDensity(void);
/* The Mac's screen size; 0 x 0 before there is one. */
void BlueGuestSize(int *width, int *height);
/* BlueGuestImage() of part of a picture whose rows are "stride" pixels. */
NSBitmapImageRep *BlueGuestImagePart(const uint32_t *pixels, int stride,
                                     int w, int h, int x, int y);
/* The window frame, in host pixels, that shows this part of the Mac screen. */
NSRect BlueHostFrame(NSRect guestRect);

/* Moves the mouse there and presses its button. */
void BlueGuestPress(int x, int y);
/* Where the host's pointer is, in the Mac's coordinates. */
NSPoint BlueGuestPointer(void);
NSData *BlueGuestPeek(uint32_t address, unsigned length);
/* A big-endian number of up to four bytes; 0 when it cannot be read. */
uint32_t BlueGuestRead(uint32_t address, unsigned length);

/* The whole guest screen, one pixel for each of the Mac's. */
NSBitmapImageRep *BlueGuestScreenImage(void);
/* Part of the guest screen, scaled to fill its BlueHostFrame(). */
NSBitmapImageRep *BlueGuestCrop(NSRect rect);
/* The same for a w x h picture as the emulator publishes them (0xAARRGGBB),
   whose top left corner is at x, y on the guest screen. */
NSBitmapImageRep *BlueGuestImage(const uint32_t *pixels, int w, int h,
                                 int x, int y);
