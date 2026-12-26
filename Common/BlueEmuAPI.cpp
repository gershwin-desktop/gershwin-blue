/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/* Built into every backend's emulator library. */

#include "BlueEmu.h"

const BlueEmuAPI *BlueEmuGetAPI(void)
{
  static const BlueEmuAPI api = {
    BlueEmuStart,
    BlueEmuRunning,
    BlueEmuSerial,
    BlueEmuLock,
    BlueEmuUnlock,
    BlueEmuScreen,
    BlueEmuWindows,
    BlueEmuWindowPixels,
    BlueEmuMouseMove,
    BlueEmuMouseButton,
    BlueEmuKey,
    BlueEmuSelectWindow,
    BlueEmuOpen,
    BlueEmuClipboardSerial,
    BlueEmuClipboard,
    BlueEmuSetClipboard,
    BlueEmuSetPaused,
    BlueEmuPeek,
  };

  return &api;
}
