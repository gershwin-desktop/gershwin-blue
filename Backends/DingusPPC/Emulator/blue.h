/*
 * Copyright (c) 2026 Simon Peter
 * Driver interface parts follow DingusPPC,
 * (C) 2018-26 The DingusPPC Development Team.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* What Blue's files in the emulator share with each other. */

#ifndef BLUE_DPPC_H
#define BLUE_DPPC_H

#include <cinttypes>
#include <functional>
#include <string>
#include <vector>

#include <core/hostevents.h>

#include "BlueEmu.h"

/* Set before the machine is made: the file with the partition map and disk
   drivers that goes in front of a disk that is a bare HFS volume. */
extern std::string blueDiskHeader;
/* A further volume to go behind such a disk, as its second partition. */
extern std::string blueDiskShared;

/* The guest's RAM, which Mac OS maps to the same addresses as it has: 0 when
   there is no machine yet. */
bool BlueGuestRead(uint32_t address, void *out, uint32_t length);

/* A window and what it looks like, w x h pixels. */
struct BlueWindowPicture
{
    BlueEmuWindow info;
    std::vector<uint32_t> pixels;
    int w, h;
};

/* The windows on the screen "screen", front to back (windows_blue.cpp). */
void BlueWindowsRead(const uint32_t *screen, int width, int height,
                     std::vector<BlueWindowPicture> &out);
void BlueWindowsForget(void);

/* Starts and stops the doing of things inside the guest (guest_blue.cpp),
   whose RAM is at "memory".  Stop returns once it is no longer used. */
void BlueGuestStart(uint8_t *memory, uint32_t size);
void BlueGuestStop(void);

/* The files of Blue's removable drives, set before the machine is made. */
extern std::vector<std::string> blueDiskSlots;

static inline bool BlueIsSlot(const std::string &path)
{
    return path.size() > 9 && path.compare(path.size() - 9, 9, ".blueslot") == 0;
}

/* Called by the event manager, on the emulation thread: puts the disks of
   Blue's drives into the machine's CD-ROM drives and takes them out. */
void BlueDrivesPoll();
/* Forgets what was in them; the machine is new. */
void BlueDrivesReset();

/* Called by the display, on the emulation thread. */
void BlueCursorPublish(const uint32_t *pixels, int width, int height);
void BlueFramePublish(const uint32_t *pixels, int width, int height);

/* Called by the event manager, on the emulation thread: hands input to the
   guest, waits while paused. */
void BlueInputPoll(const std::function<void(const KeyboardEvent &)> &keyboard,
                   const std::function<void(const MouseEvent &)> &mouse);

#endif
