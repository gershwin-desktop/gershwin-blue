/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/* The guest's windows, read from its memory. */

#ifndef BLUE_MINIVMAC_WINDOWS_H
#define BLUE_MINIVMAC_WINDOWS_H

#include <stdint.h>
#include <vector>

#include "BlueEmu.h"

struct BlueWindowPicture
{
  BlueEmuWindow info;
  std::vector<uint32_t> pixels;
  int w, h;
};

/* Copies guest memory, false when the range is not readable. */
bool BlueGuestRead(uint32_t address, void *out, uint32_t length);

/* The windows on a width x height "screen" (0xAARRGGBB), front to back. */
void BlueWindowsRead(const uint32_t *screen, int width, int height,
                     std::vector<BlueWindowPicture> &out);
/* A point where the window "address" is in the open, preferably in its title
   bar; false when there is none, or it is the front window already. */
bool BlueWindowsPoint(uint32_t address, int *x, int *y);
/* Whether a window is at this point. */
bool BlueWindowsAt(int x, int y);

#endif
