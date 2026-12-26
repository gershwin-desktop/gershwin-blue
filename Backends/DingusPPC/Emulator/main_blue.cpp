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

/* How much of the guest's low memory is kept for Blue to look at. */
static const uint32_t LowMemory = 0x1000;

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

static std::mutex lowLock;
static uint8_t low[LowMemory];
static bool lowValid;
static bool macStarted;      /* since the machine was last made */

void BlueFramePublish(const uint32_t *pixels, int width, int height)
{
    std::lock_guard<std::mutex> hold(frameLock);
    frame.assign(pixels, pixels + (size_t)width * height);
    frameWidth = width;
    frameHeight = height;
    serial++;
}

/* The guest's memory at an address, when it is in RAM and mapped there now. */
static uint8_t *guest_memory(uint32_t address, uint32_t length)
{
    uint32_t physical = address;

    if (!(ppc_state.msr & MSR::DR) || !mmu_translate_dbg(address, physical))
        return nullptr;
    MapDmaResult map = mmu_map_dma_mem(physical, length, true, true, true);
    return map.host_va && map.size >= length ? map.host_va : nullptr;
}

/* The classic Mac OS has set up its low memory. */
static bool mac_started(const uint8_t *memory)
{
    return memcmp(memory + 0xcfc, "WLSC", 4) == 0;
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
    static int unreachable;
    std::deque<Input> pending;

    {
        std::unique_lock<std::mutex> hold(inputLock);
        resumed.wait(hold, [] { return !paused; });
        pending.swap(input);
    }
    uint8_t *memory = guest_memory(0, LowMemory);
    /* The interrupt that polls can come while the guest runs with address
       translation off, when its low memory cannot be reached.  Once Mac OS is
       up, the mouse then waits for a later poll, as movement sent in its
       place would be accelerated and end somewhere else. */
    bool wait = false;
    if (!memory && macStarted && !pending.empty() && ++unreachable < 100) {
        wait = true;
    } else {
        unreachable = 0;
    }
    if (memory && mac_started(memory)) {
        macStarted = true;
        std::lock_guard<std::mutex> hold(lowLock);
        memcpy(low, memory, LowMemory);
        lowValid = true;
    }
    while (!pending.empty()) {
        const Input in = pending.front();
        if (wait && in.what != Input::Key)
            break;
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
            if (memory && mac_started(memory)) {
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
    if (!pending.empty()) {
        std::lock_guard<std::mutex> hold(inputLock);
        input.insert(input.begin(), pending.begin(), pending.end());
    }
}

/* The settings file: "key value" lines.  "bootrom", "header", "shared" and "folder"
   are
   Blue's; the rest are DingusPPC's machine settings. */
static std::map<std::string, std::string> settings;

static bool run_machine(const std::vector<char> &rom, size_t romSize)
{
    std::string machine = settings["machine"];

    if (MachineFactory::register_machine_settings(machine) < 0
        || MachineFactory::create_machine_for_id(machine, const_cast<char *>(rom.data()), romSize) < 0)
        return false;

    macStarted = false;
    static TimerInfo eventTimer;
    TimerManager::get_instance()->add_cyclic_timer(eventTimer, MSECS_TO_NSECS(11),
        [](uint64_t, uint64_t) { EventManager::get_instance()->poll_events(); });

    power_off_reason = po_none;
    power_on = true;
    ppc_exec();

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
        if (space != std::string::npos)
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
    std::lock_guard<std::mutex> hold(lowLock);

    if (!lowValid || address >= LowMemory || length > LowMemory - address)
        return 0;
    memcpy(out, low + address, length);
    return 1;
}

/* Blue reads no windows or menus of these guests, and they have no way to be
   asked for anything. */
int BlueEmuWindows(BlueEmuWindow *, int) { return 0; }
const uint32_t *BlueEmuWindowPixels(uint32_t, int *, int *, uint32_t *) { return nullptr; }
void BlueEmuSelectWindow(uint32_t, uint32_t) {}
void BlueEmuOpen(const char *) {}
uint32_t BlueEmuClipboardSerial(void) { return 0; }
uint32_t BlueEmuClipboard(char *, uint32_t) { return 0; }
void BlueEmuSetClipboard(const char *, uint32_t) {}
