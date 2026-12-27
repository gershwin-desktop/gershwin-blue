/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include "blue.h"
#include "blue_shm.h"
#include "sound.h"

#include <MemoryMgr.h>
#include <base/emulator_thread.h>
#include <rsys/keyboard.h>

#include <algorithm>
#include <cstdlib>
#include <cstring>

#include <poll.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

using namespace Executor;

BlueVideoDriver::BlueVideoDriver(IEventListener *cb, int &, char **)
    : VideoDriver(cb)
{
    struct stat st;
    void *map = MAP_FAILED;

    /* Blue may die while the guest is stopped, so no end of file would do. */
    prctl(PR_SET_PDEATHSIG, SIGKILL);
    /* stdout is Blue's log file: keep it readable after a crash. */
    setvbuf(stdout, nullptr, _IOLBF, 0);

    if(fstat(BLUE_MEMORY_FD, &st) == 0 && (size_t)st.st_size > sizeof(BlueShared))
        map = mmap(nullptr, st.st_size, PROT_READ | PROT_WRITE, MAP_SHARED, BLUE_MEMORY_FD, 0);
    if(map == MAP_FAILED)
    {
        fprintf(stderr, "This Executor is run by Blue.\n");
        exit(1);
    }
    shared_ = static_cast<BlueShared *>(map);
    sound_driver = new BlueSound();
}

bool BlueVideoDriver::setMode(int width, int height, int bpp, bool grayscale_p)
{
    std::lock_guard lk(mutex_);

    if(width == 0)
        width = framebuffer_.width ? framebuffer_.width : shared_->maxWidth;
    if(height == 0)
        height = framebuffer_.height ? framebuffer_.height : shared_->maxHeight;
    if(bpp == 0)
        bpp = framebuffer_.bpp ? framebuffer_.bpp : 8;
    width = std::min<int>(width, shared_->maxWidth);
    height = std::min<int>(height, shared_->maxHeight);
    if(!isAcceptableMode(width, height, bpp, grayscale_p))
        return false;

    framebuffer_ = Framebuffer(width, height, bpp);
    framebuffer_.grayscale = grayscale_p;
    buffer_.assign((size_t)width * height, 0xFF000000);
    dirtyRects_.add(0, 0, height, width);
    return true;
}

void BlueVideoDriver::publish()
{
    std::lock_guard lk(mutex_);
    auto rects = dirtyRects_.getAndClear();

    if(rects.empty() || buffer_.empty())
        return;
    updateBuffer(framebuffer_, buffer_.data(), width(), height(), rects);

    shared_->sequence.fetch_add(1);
    shared_->width = width();
    shared_->height = height();
    std::memcpy(BluePixels(shared_), buffer_.data(), buffer_.size() * 4);
    shared_->sequence.fetch_add(1, std::memory_order_release);
    shared_->serial.fetch_add(1);
}

void BlueVideoDriver::runEventLoop()
{
    BlueMessage message;
    size_t have = 0;
    auto next = std::chrono::steady_clock::now();
    /* Programs with a scrap of their own hand it over when they are
       suspended, and Blue cannot say when its window loses the focus: so
       suspend and resume the program shortly after it copied or cut. */
    auto never = std::chrono::steady_clock::time_point::max();
    auto handOver = never;
    bool command = false;

    while(!done_)
    {
        pollfd fd = { BLUE_SOCKET_FD, POLLIN, 0 };

        if(poll(&fd, 1, 10) > 0)
        {
            ssize_t n = read(BLUE_SOCKET_FD, reinterpret_cast<char *>(&message) + have,
                             sizeof(message) - have);

            if(n == 0)
                _exit(0); /* Blue has gone. */
            if(n > 0 && (have += n) == sizeof(message))
            {
                have = 0;
                switch(message.type)
                {
                    case BlueMouseMove:
                        callbacks_->mouseMoved(message.a, message.b);
                        break;
                    case BlueMouseButton:
                        callbacks_->mouseButtonEvent(message.a != 0);
                        break;
                    case BlueKey:
                        callbacks_->keyboardEvent(message.b != 0, message.a & 0x7F);
                        if(message.a == MKV_CLOVER)
                            command = message.b != 0;
                        else if(command && message.b && (message.a == MKV_c || message.a == MKV_x))
                            handOver = std::chrono::steady_clock::now()
                                + std::chrono::milliseconds(500);
                        break;
                    case BlueClipChanged:
                        /* Programs with a scrap of their own read ours when
                           they are resumed. */
                        callbacks_->resumeEvent(true);
                        break;
                    case BlueSelectWindow:
                        select_ = message.a;
                        break;
                    case BlueQuit:
                        callbacks_->requestQuit();
                        break;
                }
            }
        }
        /* Not while Command is held, which suspending would release. */
        if(!command && std::chrono::steady_clock::now() >= handOver)
        {
            handOver = never;
            callbacks_->suspendEvent();
            callbacks_->resumeEvent(false);
        }
        if(std::chrono::steady_clock::now() >= next)
        {
            publish();
            /* Windows are read where the guest's memory holds still. */
            if(!posted_.exchange(true))
                runOnEmulatorThread([this] {
                    publishWindows();
                    posted_ = false;
                });
            next = std::chrono::steady_clock::now() + std::chrono::milliseconds(30);
        }
    }
}

void BlueVideoDriver::endEventLoop()
{
    done_ = true;
}

/* The guest has copied. */
void BlueVideoDriver::putScrap(OSType type, LONGINT length, char *p, int)
{
    if(type != "TEXT"_4 || length < 0)
        return;
    length = std::min<LONGINT>(length, BlueClipMax);
    hostAtPut_ = shared_->hostSerial.load();
    shared_->guestSequence.fetch_add(1);
    std::memcpy(shared_->guestClip, p, length);
    shared_->guestLength = length;
    shared_->guestSequence.fetch_add(1, std::memory_order_release);
    shared_->guestSerial.fetch_add(1);
}

/* The guest pastes: the host's text if that is newer than the guest's own. */
LONGINT BlueVideoDriver::getScrap(OSType type, Handle h)
{
    if(type != "TEXT"_4 || shared_->hostSerial.load() == hostAtPut_)
        return -1;

    uint32_t length = std::min(shared_->hostLength, (uint32_t)BlueClipMax);

    SetHandleSize(h, length);
    if(LM(MemErr) != noErr)
        return -1;
    std::memcpy(*h, shared_->hostClip, length);
    return length;
}
