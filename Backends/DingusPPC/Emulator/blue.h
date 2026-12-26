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

#include <core/hostevents.h>

#include "BlueEmu.h"

/* Set before the machine is made: the file with the partition map and disk
   drivers that goes in front of a disk that is a bare HFS volume. */
extern std::string blueDiskHeader;
/* A further volume to go behind such a disk, as its second partition. */
extern std::string blueDiskShared;

/* Called by the display, on the emulation thread. */
void BlueFramePublish(const uint32_t *pixels, int width, int height);

/* Called by the event manager, on the emulation thread: hands input to the
   guest, keeps the copy of its low memory and waits while paused. */
void BlueInputPoll(const std::function<void(const KeyboardEvent &)> &keyboard,
                   const std::function<void(const MouseEvent &)> &mouse);

#endif
