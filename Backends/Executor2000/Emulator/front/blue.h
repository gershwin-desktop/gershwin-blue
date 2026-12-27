/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#pragma once

#include <vdriver/vdriver.h>

#include <atomic>
#include <cstdint>
#include <map>
#include <mutex>
#include <string>
#include <vector>

struct BlueShared;

/* The screen and input of Blue's Executor process (see blue_shm.h). */
class BlueVideoDriver : public Executor::VideoDriver
{
public:
    BlueVideoDriver(Executor::IEventListener *cb, int &argc, char **argv);

    bool setMode(int width, int height, int bpp, bool grayscale_p) override;
    void runEventLoop() override;
    void noteUpdatesDone() override;
    void endEventLoop() override;
    void putScrap(Executor::OSType type, Executor::LONGINT length, char *p, int count) override;
    Executor::LONGINT getScrap(Executor::OSType type, Executor::Handle h) override;

protected:
    void requestUpdate() override {}

private:
    /* A window's picture, with what was covered as last seen. */
    struct Picture
    {
        int w = 0, h = 0;
        uint32_t version = 0;
        std::vector<uint32_t> pixels;
    };

    void publish();
    /* These two run on the emulator thread. */
    void publishWindows();
    void readProgram();

    BlueShared *shared_ = nullptr;
    std::vector<uint32_t> buffer_;
    std::atomic<bool> done_{ false };
    std::atomic<uint32_t> hostAtPut_{ 0 };

    std::atomic<bool> posted_{ false };
    std::atomic<uint32_t> select_{ 0 };
    std::map<uint32_t, Picture> pictures_;
    std::vector<uint8_t> owner_;
    uint32_t versions_ = 0;
    std::string program_;
    int programFile_ = 0;
    uint64_t launches_ = 0;
};
