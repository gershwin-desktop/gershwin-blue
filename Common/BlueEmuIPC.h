/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What Blue and an emulator process share.  The process (BlueEmuHost.cpp) gets
 * a socket as descriptor BlueSocketFD, whose end of file tells each side that
 * the other has gone, and a memory file as descriptor BlueMemoryFD, holding a
 * BlueShared followed by the pictures.  Calls that give nothing back are
 * messages on the socket; what the guest shows is read from the memory.
 */

#ifndef BLUE_EMU_IPC_H
#define BLUE_EMU_IPC_H

#include <errno.h>
#include <pthread.h>
#include <stdint.h>

#include <atomic>

#include "BlueEmu.h"

enum
{
  BlueSocketFD = 3,
  BlueMemoryFD = 4,
  BlueWindowMax = 64,
  BlueRangeMax = 4,
  BlueClipMax = 256 * 1024,
  BluePeekMax = 32 * 1024,
  BluePathMax = 1024,
  BlueLinkMax = 2048
};

/* Room for the pictures.  Only the pages written to take up memory. */
static const size_t BlueScreenBytes = 64 * 1024 * 1024;
static const size_t BluePieceBytes = 192 * 1024 * 1024;

struct BlueShared
{
  /* Counts the frames published. */
  std::atomic<uint32_t> serial;
  /* Held while the pictures and the window list are read or written. */
  pthread_mutex_t lock;

  int32_t width, height;                /* of the screen; 0 before there is one */
  int32_t windows;
  BlueEmuWindow list[BlueWindowMax];    /* front to back */
  struct
  {
    uint64_t offset;                    /* into the window pictures */
    int32_t w, h;
    uint32_t version;
  } piece[BlueWindowMax];               /* what list[i] looks like */

  /* Guest memory that lies in one piece in the emulator, which Blue then
     reads without asking (BlueEmuMemory in BlueEmu.h).  "ranges" is -1 until
     the emulator has been asked. */
  std::atomic<int32_t> ranges;
  struct
  {
    uint32_t address, length;
    uint64_t host;
  } range[BlueRangeMax];

  int32_t apps;                         /* held by "lock" as well */
  BlueEmuApp app[BlueEmuAppMax];

  std::atomic<uint32_t> guestClipSerial;
  uint32_t guestClipLength, hostClipLength;
  char guestClip[BlueClipMax], hostClip[BlueClipMax];

  BlueEmuCursor cursor;                 /* held by "lock" */
  /* Set by the emulator once the guest has shut itself down. */
  std::atomic<int32_t> shutDown;
  /* The whole clipboard (BlueEmu.h); the bytes follow the pictures.
     "scraps" says whether the emulator has it.  All held by "lock". */
  int32_t scraps;
  uint32_t guestScrapLength, hostScrapLength;
  /* The last link asked for; the serial counts them. */
  std::atomic<uint32_t> linkSerial;
  uint32_t linkLength;
  char link[BlueLinkMax];
  /* The emulator's BlueEmuDensity(), for the pictures; held by "lock". */
  int32_t density;
  /* The emulator's BlueEmuHeartbeat(). */
  std::atomic<uint32_t> heartbeat;
  /* CLOCK_MONOTONIC seconds when it last played sound or moved much data. */
  std::atomic<int64_t> busyAt;
};

static inline uint32_t *BlueScreenPixels(BlueShared *shared)
{
  return reinterpret_cast<uint32_t *>(shared + 1);
}

static inline char *BluePieces(BlueShared *shared)
{
  return reinterpret_cast<char *>(shared + 1) + BlueScreenBytes;
}

static inline uint8_t *BlueGuestScrap(BlueShared *shared)
{
  return reinterpret_cast<uint8_t *>(BluePieces(shared) + BluePieceBytes);
}

static inline uint8_t *BlueHostScrap(BlueShared *shared)
{
  return BlueGuestScrap(shared) + BlueEmuScrapMax;
}

static const size_t BlueSharedSize
  = sizeof(BlueShared) + BlueScreenBytes + BluePieceBytes
    + 2 * (size_t)BlueEmuScrapMax;

/* The emulator may die holding the lock; the other side carries on. */
static inline void BlueSharedLock(BlueShared *shared)
{
  if (pthread_mutex_lock(&shared->lock) == EOWNERDEAD)
    {
      pthread_mutex_consistent(&shared->lock);
    }
}

/* One message to the emulator, followed by "length" bytes. */
struct BlueMessage
{
  int32_t type, a, b;
  uint32_t length;
};

enum
{
  BlueMouseMoveMessage,     /* a, b: x, y */
  BlueMouseButtonMessage,   /* a: down */
  BlueKeyMessage,           /* a: Mac key code, b: down */
  BlueSelectWindowMessage,  /* a: address, b: layer */
  BlueOpenMessage,          /* followed by the Mac path */
  BlueClipboardMessage,     /* the text is in hostClip */
  BluePausedMessage,        /* a: paused */
  BluePeekMessage,          /* a: address, b: length; answered by a byte,
                               1 when readable, and the bytes */
  BlueMutedMessage,         /* a: muted */
  BlueFrontAppMessage,      /* a, b: the program's number, high and low */
  BlueQuitAppMessage,       /* as above */
  BlueScrapMessage,         /* the items are in the host scrap */
  BlueOpenInMessage         /* as above, followed by the Mac path */
};

#endif
