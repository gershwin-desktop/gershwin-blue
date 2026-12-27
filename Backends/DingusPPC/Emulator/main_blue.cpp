/*
 * Copyright (c) 2026 Simon Peter
 * Driver interface parts follow DingusPPC,
 * (C) 2018-26 The DingusPPC Development Team.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* DingusPPC run inside Blue: what its main.cpp does, and the calls that Blue
   makes (BlueEmu.h). */

#include <core/hostevents.h>
#include <core/timermanager.h>
#include <cpu/ppc/ppcemu.h>
#include <cpu/ppc/ppcmmu.h>
#include <devices/common/adb/adbkeyboard.h>
#include <machines/machinebase.h>
#include <machines/machinefactory.h>
#include <loguru.hpp>

#include <atomic>
#include <algorithm>
#include <cstring>
#include <deque>
#include <fstream>
#include <map>
#include <memory>
#include <mutex>
#include <condition_variable>
#include <pthread.h>
#include <stdexcept>
#include <string>
#include <thread>
#include <unistd.h>
#include <vector>

#include "blue.h"

std::string blueDiskHeader;
std::string blueDiskShared;
std::vector<std::string> blueDiskSlots;

/* How much RAM the machine has (rambank1_size in the settings). */
static const uint32_t RamSize = 256 << 20;

/* Where the guest's RAM is, once the machine is made.  Mac OS runs without
   virtual memory here and maps RAM to the addresses it is at, so that it can
   be read, and its low memory written, without going through the MMU. */
static std::atomic<uint8_t *> ram{nullptr};

static std::atomic<bool> running{false};
static std::atomic<bool> paused{false};
static std::atomic<uint32_t> serial{0};

static std::mutex frameLock;
static std::vector<uint32_t> frame;
static int frameWidth, frameHeight;

static std::mutex inputLock;
static std::condition_variable resumed;
struct Input
{
    enum { Move, Button, Key } what;
    int a, b;
};
static std::deque<Input> input;

/* Held by frameLock. */
static std::vector<BlueWindowPicture> windows;
static std::map<uint32_t, std::pair<std::vector<uint32_t>, uint32_t>> versions;
static BlueEmuCursor cursor;

/* The classic Mac OS has set up its low memory. */
static bool mac_started(const uint8_t *memory)
{
    return memory && memcmp(memory + 0xcfc, "WLSC", 4) == 0;
}

bool BlueGuestRead(uint32_t address, void *out, uint32_t length)
{
    const uint8_t *memory = ram;

    if (!memory || address >= RamSize || length > RamSize - address)
        return false;
    memcpy(out, memory + address, length);
    return true;
}

void BlueFramePublish(const uint32_t *pixels, int width, int height)
{
    std::vector<BlueWindowPicture> now;

    if (mac_started(ram))
        BlueWindowsRead(pixels, width, height, now);

    std::lock_guard<std::mutex> hold(frameLock);
    frame.assign(pixels, pixels + (size_t)width * height);
    frameWidth = width;
    frameHeight = height;
    /* A window's number goes up when its picture changes. */
    std::map<uint32_t, std::pair<std::vector<uint32_t>, uint32_t>> next;
    for (const BlueWindowPicture &w : now) {
        auto &kept = next[w.info.address];
        auto was = versions.find(w.info.address);
        if (was != versions.end())
            kept = was->second;
        if (kept.first != w.pixels) {
            kept.first = w.pixels;
            kept.second++;
        }
    }
    versions.swap(next);
    windows.swap(now);
    serial++;
}

/* The pointer as the video card has it, with the hot spot Mac OS has for it
   (TheCrsr in low memory). */
void BlueCursorPublish(const uint32_t *pixels, int width, int height)
{
    uint8_t spot[4] = { 0 };

    BlueGuestRead(0x884, spot, 4);
    std::lock_guard<std::mutex> hold(frameLock);
    BlueEmuCursor next{};
    next.w = next.h = 32;
    next.hotX = std::min<int>(spot[3], 31);
    next.hotY = std::min<int>(spot[1], 31);
    for (int y = 0; y < 32 && y < height; y++)
        for (int x = 0; x < 32 && x < width; x++)
            next.argb[y * 32 + x] = pixels[(size_t)y * width + x];
    next.serial = cursor.serial;
    if (memcmp(&next, &cursor, sizeof(next)) != 0) {
        next.serial++;
        cursor = next;
    }
}

/* The mouse says only how far it moved, and Mac OS accelerates that, so put
   the pointer in place through the low memory globals it is read from. */
static void place_pointer(uint8_t *memory, int x, int y)
{
    uint8_t point[4] = { (uint8_t)(y >> 8), (uint8_t)y, (uint8_t)(x >> 8), (uint8_t)x };

    memcpy(memory + 0x828, point, 4);      /* MTemp */
    memcpy(memory + 0x82c, point, 4);      /* RawMouse */
    memory[0x8ce] = memory[0x8cf];         /* CrsrNew = CrsrCouple */
}

void BlueInputPoll(const std::function<void(const KeyboardEvent &)> &keyboard,
                   const std::function<void(const MouseEvent &)> &emit)
{
    static uint8_t buttons;
    static int lastX, lastY;
    std::deque<Input> pending;

    {
        std::unique_lock<std::mutex> hold(inputLock);
        resumed.wait(hold, [] { return !paused; });
        pending.swap(input);
    }
    if (!ram) {
        MapDmaResult map = mmu_map_dma_mem(0, RamSize, false, true, true);
        if (map.host_va && map.size >= RamSize) {
            ram = map.host_va;
            BlueGuestStart(map.host_va, RamSize);
        }
    }
    uint8_t *memory = ram;
    while (!pending.empty()) {
        const Input in = pending.front();
        pending.pop_front();
        if (in.what == Input::Key) {
            KeyboardEvent key{};
            key.key = in.a;
            key.flags = in.b ? KEYBOARD_EVENT_DOWN : KEYBOARD_EVENT_UP;
            keyboard(key);
            /* A keyboard reports its power key in both bytes of one answer;
               one alone means nothing to Mac OS. */
            if (in.a == AdbKey_Power)
                keyboard(key);
            continue;
        }
        MouseEvent mouse{};
        if (in.what == Input::Move) {
            if (mac_started(memory)) {
                place_pointer(memory, in.a, in.b);
            } else {
                mouse.xrel = in.a - lastX;
                mouse.yrel = in.b - lastY;
            }
            lastX = in.a;
            lastY = in.b;
            mouse.flags = MOUSE_EVENT_MOTION;
        } else {
            buttons = in.a ? 1 : 0;
            mouse.flags = MOUSE_EVENT_BUTTON;
        }
        mouse.xabs = lastX;
        mouse.yabs = lastY;
        mouse.buttons_state = buttons;
        emit(mouse);
    }
}

/* The settings file: "key value" lines.  "bootrom", "header", "shared", "drive" (one per line) and "folder"
   are
   Blue's; the rest are DingusPPC's machine settings. */
static std::map<std::string, std::string> settings;

static bool run_machine(const std::vector<char> &rom, size_t romSize)
{
    std::string machine = settings["machine"];

    if (MachineFactory::register_machine_settings(machine) < 0
        || MachineFactory::create_machine_for_id(machine, const_cast<char *>(rom.data()), romSize) < 0)
        return false;

    BlueDrivesReset();
    static TimerInfo eventTimer;
    TimerManager::get_instance()->add_cyclic_timer(eventTimer, MSECS_TO_NSECS(11),
        [](uint64_t, uint64_t) { EventManager::get_instance()->poll_events(); });

    power_off_reason = po_none;
    power_on = true;
    ppc_exec();

    /* A restart makes a new machine, with its RAM elsewhere. */
    ram = nullptr;
    BlueGuestStop();
    BlueWindowsForget();
    TimerManager::get_instance()->cancel_all_timers();
    EventManager::get_instance()->disconnect_handlers();
    delete gMachineObj.release();       /* also saves the NVRAM */
    return power_off_reason == po_restart;
}

static void emulate(std::string prefs)
{
    std::ifstream file(prefs);
    std::string line;

    while (std::getline(file, line)) {
        size_t space = line.find(' ');
        if (space == std::string::npos)
            continue;
        if (line.substr(0, space) == "drive")
            blueDiskSlots.push_back(line.substr(space + 1));
        else
            settings[line.substr(0, space)] = line.substr(space + 1);
    }
    blueDiskHeader = settings["header"];
    blueDiskShared = settings["shared"];

    /* A fatal error ends the emulator, not Blue. */
    loguru::g_stderr_verbosity = loguru::Verbosity_WARNING;
    loguru::set_fatal_handler([](const loguru::Message &message) {
        throw std::runtime_error(message.message);
    });
    MachineFactory::get_setting_value = [](const std::string &name) -> std::optional<std::string> {
        auto it = settings.find(name);
        if (it == settings.end())
            return std::nullopt;
        return it->second;
    };
    g_realtime = true;

    try {
        /* nvram.bin and pram.bin go into the working folder. */
        if (chdir(settings["folder"].c_str()) != 0)
            throw std::runtime_error("cannot open the backend's folder");
        std::vector<char> rom(4 * 1024 * 1024, 0);
        std::string path = settings["bootrom"];
        size_t size = MachineFactory::read_boot_rom(path, rom.data());
        if (size == 0)
            throw std::runtime_error("cannot read the ROM");
        while (run_machine(rom, size))
            ;
    } catch (const std::exception &error) {
        fprintf(stderr, "Blue: DingusPPC stopped: %s\n", error.what());
    }
    running = false;
}

int BlueEmuStart(const char *vmdir)
{
    static bool started;

    if (started)
        return 0;
    started = true;
    running = true;
    std::thread(emulate, std::string(vmdir) + "/prefs").detach();
    return 1;
}

int BlueEmuRunning(void) { return running; }

uint32_t BlueEmuSerial(void) { return serial; }
void BlueEmuLock(void) { frameLock.lock(); }
void BlueEmuUnlock(void) { frameLock.unlock(); }

const uint32_t *BlueEmuScreen(int *width, int *height)
{
    if (frame.empty())
        return nullptr;
    *width = frameWidth;
    *height = frameHeight;
    return frame.data();
}

static void post(const Input &in)
{
    {
        std::lock_guard<std::mutex> hold(inputLock);
        input.push_back(in);
    }
    resumed.notify_one();
}

void BlueEmuMouseMove(int x, int y) { post({Input::Move, x, y}); }
void BlueEmuMouseButton(int down) { post({Input::Button, down, 0}); }
void BlueEmuKey(int code, int down) { post({Input::Key, code, down}); }

void BlueEmuSetPaused(int on)
{
    {
        std::lock_guard<std::mutex> hold(inputLock);
        paused = on != 0;
    }
    resumed.notify_one();
}

int BlueEmuPeek(uint32_t address, void *out, uint32_t length)
{
    return BlueGuestRead(address, out, length);
}

int BlueEmuMemory(BlueEmuRange *out, int max)
{
    const uint8_t *memory = ram;

    if (!memory || max < 1)
        return 0;
    out[0] = { 0, RamSize, memory };
    return 1;
}

int BlueEmuWindows(BlueEmuWindow *out, int max)
{
    const int n = std::min<int>(windows.size(), max);

    for (int i = 0; i < n; i++)
        out[i] = windows[i].info;
    return n;
}

const uint32_t *BlueEmuWindowPixels(uint32_t address, int *w, int *h, uint32_t *version)
{
    for (const BlueWindowPicture &window : windows)
        if (window.info.address == address) {
            *w = window.w;
            *h = window.h;
            *version = versions[address].second;
            return window.pixels.data();
        }
    return nullptr;
}

int BlueEmuCursorImage(BlueEmuCursor *out)
{
    std::lock_guard<std::mutex> hold(frameLock);

    if (!cursor.serial)
        return 0;
    *out = cursor;
    return 1;
}

/* The clipboard is not carried over. */
uint32_t BlueEmuClipboardSerial(void) { return 0; }
uint32_t BlueEmuClipboard(char *, uint32_t) { return 0; }
void BlueEmuSetClipboard(const char *, uint32_t) {}
