/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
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
    BlueEmuSetMuted,
    BlueEmuApps,
    BlueEmuFrontApp,
    BlueEmuQuitApp,
    BlueEmuCursorImage,
#ifdef BLUE_EMU_CRASHED
    BlueEmuCrashed,
#endif
  };

  return &api;
}
