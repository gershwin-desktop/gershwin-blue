/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * What the parts of the Executor backend's emulator share.  Executor runs
 * two threads of interest here: the guest's, on which its memory may be
 * walked and its Toolbox called (at its event calls), and the video
 * thread, which hands out the frames.
 */

#ifndef BLUE_MACPHOENIX_SHARED_H
#define BLUE_MACPHOENIX_SHARED_H

#include "BlueEmu.h"

#include <cstdint>
#include <mutex>
#include <string>
#include <vector>

struct Box
{
  int left, top, right, bottom;
};

/* A window as the guest has it: where, and the rectangles it covers. */
struct Seen
{
  BlueEmuWindow info;
  std::vector<Box> shape;
};

struct Layout
{
  std::vector<Seen> windows;    /* front to back */
  std::vector<Box> hidden;      /* open menus of the menu bar */
  int width = 0, height = 0;    /* of the Mac's screen */
};

/* windows.cpp, on the guest's thread. */
Layout BlueReadLayout(void);
std::vector<BlueEmuApp> BlueReadApps(void);
/* Carries out what Blue asked for that needs the Toolbox. */
void BlueSelect(uint32_t window);
void BlueFront(uint32_t pid);
void BlueQuitProgram(uint32_t pid);
void BlueOpenFile(const std::string &macPath, uint32_t pid);

/* sound.cpp: 48 kHz 16 bit big endian stereo; false to be offered again. */
bool BluePlay(const uint8_t *data, uint32_t frames);

#endif
