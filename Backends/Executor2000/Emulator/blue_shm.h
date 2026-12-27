/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the library in Blue and the Executor process share.  Executor is a
 * process of its own: it keeps global state, takes SIGALRM and calls exit()
 * and abort(), none of which would do inside Blue.  It gets a socket for
 * input as descriptor BLUE_SOCKET_FD, whose end of file tells each side that
 * the other has gone, and this memory as descriptor BLUE_MEMORY_FD.
 */

#ifndef BLUE_SHM_H
#define BLUE_SHM_H

#include <stddef.h>
#include <stdint.h>

#include <atomic>

#define BLUE_SOCKET_FD 3
#define BLUE_MEMORY_FD 4

enum { BlueClipMax = 256 * 1024 };

struct BlueShared
{
    /* The screen.  "sequence" is odd while Executor writes; "serial" counts
       the frames.  width * height pixels, 0xAARRGGBB, follow this. */
    std::atomic<uint32_t> sequence, serial;
    uint32_t maxWidth, maxHeight, width, height;

    /* Text clipboards, MacRoman with CR line ends, each way. */
    std::atomic<uint32_t> guestSequence, guestSerial;
    uint32_t guestLength;
    char guestClip[BlueClipMax];

    std::atomic<uint32_t> hostSequence, hostSerial;
    uint32_t hostLength;
    char hostClip[BlueClipMax];
};

static inline uint32_t *BluePixels(BlueShared *shared)
{
    return reinterpret_cast<uint32_t *>(shared + 1);
}

/*
 * After the screen's pixels: the guest's windows and running program, for
 * Blue to show each window on its own, and where guest memory lies in
 * Executor, for Blue to read menus and window records from it.
 */
enum { BlueWindowMax = 64, BlueIconSide = 32, BlueRangeMax = 4 };

struct BlueSharedWindow
{
    uint32_t address;            /* guest window record, or open pop-up menu */
    int32_t x, y, w, h;          /* the whole window, on the guest screen */
    int32_t contentTop, hilited, floating;
    uint32_t version;            /* changes with the pixels */
    uint32_t offset;             /* of its w * h pixels in the pool */
    char title[256];             /* MacRoman */
};

struct BlueSharedWindows
{
    /* Odd while Executor writes. */
    std::atomic<uint32_t> sequence;
    uint32_t count;              /* front to back */
    BlueSharedWindow window[BlueWindowMax];

    /* The running program: none while "id" is 0. */
    uint64_t id;
    char name[32];               /* MacRoman */
    int32_t finder;              /* Executor's file browser */
    uint32_t partition, partitionSize;
    int32_t iconSize;
    uint32_t icon[BlueIconSide * BlueIconSide];

    /* The guest address's top two bits pick the range; the host address is
       the guest one plus "offset". */
    uint64_t offset[BlueRangeMax], size[BlueRangeMax];
};

/* How many pixels of windows fit in the pool. */
static inline size_t BluePoolPixels(uint32_t maxWidth, uint32_t maxHeight)
{
    return (size_t)maxWidth * maxHeight * 4;
}

static inline BlueSharedWindows *BlueWindowList(BlueShared *shared)
{
    size_t screen = (size_t)shared->maxWidth * shared->maxHeight * 4;
    size_t at = (sizeof(BlueShared) + screen + 7) & ~(size_t)7;

    return reinterpret_cast<BlueSharedWindows *>(
        reinterpret_cast<char *>(shared) + at);
}

static inline uint32_t *BluePool(BlueShared *shared)
{
    return reinterpret_cast<uint32_t *>(BlueWindowList(shared) + 1);
}

static inline size_t BlueSharedSize(uint32_t maxWidth, uint32_t maxHeight)
{
    return sizeof(BlueShared) + (size_t)maxWidth * maxHeight * 4 + 8
        + sizeof(BlueSharedWindows) + BluePoolPixels(maxWidth, maxHeight) * 4;
}

/* One input message. */
struct BlueMessage
{
    int32_t type, a, b;
};

enum
{
    BlueMouseMove,   /* a, b: x, y */
    BlueMouseButton, /* a: down */
    BlueKey,         /* a: Mac key code, b: down */
    BlueClipChanged,
    BlueSelectWindow, /* a: its guest window record */
    BlueQuit
};

#endif
