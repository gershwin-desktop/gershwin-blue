/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * The whole interface between Blue and the emulator built into it
 * (libSheepRazor.so).  All calls are safe from the main thread.
 * Coordinates are guest global pixels; pixels are 0xAARRGGBB.
 */

#ifndef BLUE_EMU_H
#define BLUE_EMU_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* One visible guest window.  Lists are front to back. */
typedef struct
{
  uint32_t address;      /* guest window record: stable identity */
  uint32_t layer;        /* owning application */
  int x, y, w, h;        /* bounds of the whole window, title bar included */
  int contentTop;        /* guest y where the content starts */
  int hilited;
  int floating;
  char title[256];       /* MacRoman */
} BlueEmuWindow;

/* Starts the emulator for a .sheepvm folder on a thread of its own, once.
   Returns 0 when the thread could not be started. */
int BlueEmuStart(const char *vmdir);
/* 0 once Mac OS has shut down or the emulator has given up. */
int BlueEmuRunning(void);

/* A frame is published about 30 times a second; the serial counts them.
   Lock, read, unlock: nothing returned outlives BlueEmuUnlock(). */
uint32_t BlueEmuSerial(void);
void BlueEmuLock(void);
void BlueEmuUnlock(void);
/* The whole guest screen, or NULL before there is one. */
const uint32_t *BlueEmuScreen(int *width, int *height);
int BlueEmuWindows(BlueEmuWindow *out, int max);
/* What one window looks like, w x h pixels, also where other guest windows
   cover it (as last seen there).  Alpha is 0 outside the window's shape.
   *version changes when the pixels do. */
const uint32_t *BlueEmuWindowPixels(uint32_t address, int *w, int *h,
                                    uint32_t *version);

/* Input. */
void BlueEmuMouseMove(int x, int y);
void BlueEmuMouseButton(int down);
void BlueEmuKey(int macKeyCode, int down);
/* Asks Mac OS to bring a window, and its application, to the front. */
void BlueEmuSelectWindow(uint32_t address, uint32_t layer);
/* Asks the Finder to open a file, named as a Mac path such as
   "Blue Environment Shared:ResEdit:ResEdit". */
void BlueEmuOpen(const char *macPath);

/* The guest's text clipboard: MacRoman, lines ending in CR. */
uint32_t BlueEmuClipboardSerial(void);          /* changes with each guest copy */
uint32_t BlueEmuClipboard(char *out, uint32_t max);   /* bytes written */
void BlueEmuSetClipboard(const char *text, uint32_t length);

/* Stops the guest from running (it uses no processor time), and resumes it. */
void BlueEmuSetPaused(int paused);

/* Copies guest memory; 0 when the range is not readable. */
int BlueEmuPeek(uint32_t address, void *out, uint32_t length);

#ifdef __cplusplus
}
#endif

#endif
