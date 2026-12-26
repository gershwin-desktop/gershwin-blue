/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#pragma once

#include <vdriver/vdriver.h>

#include <atomic>
#include <cstdint>
#include <vector>

struct BlueShared;

/* The screen and input of Blue's Executor process (see blue_shm.h). */
class BlueVideoDriver : public Executor::VideoDriver
{
public:
    BlueVideoDriver(Executor::IEventListener *cb, int &argc, char **argv);

    bool setMode(int width, int height, int bpp, bool grayscale_p) override;
    void runEventLoop() override;
    void endEventLoop() override;
    void putScrap(Executor::OSType type, Executor::LONGINT length, char *p, int count) override;
    Executor::LONGINT getScrap(Executor::OSType type, Executor::Handle h) override;

protected:
    void requestUpdate() override {}

private:
    void publish();

    BlueShared *shared_ = nullptr;
    std::vector<uint32_t> buffer_;
    std::atomic<bool> done_{ false };
    std::atomic<uint32_t> hostAtPut_{ 0 };
};
