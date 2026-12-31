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
    BlueEmuOpenIn,
    BlueEmuHeartbeat,
    BlueEmuBusy,
    BlueEmuKill,
#ifdef BLUE_EMU_CRASHED
    BlueEmuCrashed,
#else
    0,     /* only Blue's side knows; the calls below keep their places */
#endif
    BlueEmuScrap,
    BlueEmuSetScrap,
    BlueEmuLink,
    BlueEmuDensity,
  };

  return &api;
}
