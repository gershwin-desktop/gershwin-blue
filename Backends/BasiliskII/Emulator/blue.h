/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/* What the parts of Blue's drivers for Basilisk II tell each other, and what
   the patches in ../patches call. */

#ifndef BLUE_BASILISK_H
#define BLUE_BASILISK_H

#include <stdint.h>
#include <string>
#include <vector>

#include "BlueEmu.h"

struct M68kRegisters;

/* guest_blue.cpp */
void BlueGuestInstall(void);                    /* while the Mac starts */
void BlueGuestTick(void);                       /* at every 60 Hz interrupt */
void BlueGuestEvent(const M68kRegisters *regs); /* an event is being fetched */
bool BlueGuestSelectPending(void);

/* windows_blue.cpp: reads the guest's window list and keeps the pixels of
   each window; "screen" is width x height, 0xAARRGGBB. */
struct BlueWindowPicture
{
  BlueEmuWindow info;
  std::vector<uint32_t> pixels;
  int w, h;
};
void BlueWindowsRead(const uint32_t *screen, int width, int height,
                     std::vector<BlueWindowPicture> &out);
void BlueWindowsForget(void);
bool BlueGuestRead(uint32_t address, void *out, uint32_t length);

/* clip_blue.cpp */
bool BlueClipboardTake(std::string &text);      /* host text for the guest */
bool BlueClipboardWaiting(void);
void BlueClipboardPutting(bool putting);

/* pause_blue.cpp */
void BlueEmuPausePoint(void);

/* library_blue.cpp */
void BlueEmuExiting(void);                      /* before the memory goes */
void BlueEmuExited(int status);

#endif
