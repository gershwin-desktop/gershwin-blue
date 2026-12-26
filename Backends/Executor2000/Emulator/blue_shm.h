/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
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
    BlueQuit
};

#endif
