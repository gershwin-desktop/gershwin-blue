/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * What Blue has the guest do: bring a window or a program to the front, open
 * a file, quit a program, and tell which programs run.  Ported from the
 * guest code for SheepShaver and Basilisk II (../../SheepRazor/Emulator,
 * ../../BasiliskII/Emulator).
 *
 * The Toolbox may only be called where an application may call it, so a
 * routine of ours is put in the GetNextEvent filter (jGNEFilter), which the
 * Event Manager calls whenever an application fetches an event.  DingusPPC
 * has no way for that routine to call us, so it looks at a word of guest
 * memory: when we have something to do, it waits there while a thread of
 * ours writes 68k code for it to run, one call at a time.
 */

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <deque>
#include <map>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "blue.h"

/* Low memory. */
enum { Ticks = 0x016a, jGNEFilter = 0x029a, CurApName = 0x0910,
       ApplScratch = 0x0a78, GhostWindow = 0x0a84, MenuList = 0x0a1c };

/* Our block in the guest's system heap. */
enum {
    FILTER = 0,         /* the event filter */
    WORK = 0x80,        /* word: we have something to do */
    STATE = 0x82,       /* word: see below */
    RESULT = 0x84,      /* d0 of the call made */
    CODE = 0x90,        /* a call being made */
    NAME = 0x110,       /* Str255 */
    SPEC = 0x210,       /* FSSpec, 70 bytes */
    PSN = 0x260,        /* serial numbers, 8 bytes each */
    OTHER = 0x268,
    INFO = 0x270,       /* ProcessInfoRec, 60 bytes */
    PROCESS = 0x2b0,    /* Str32 */
    APPSPEC = 0x2e0,    /* FSSpec */
    PB = 0x330,         /* parameter block, 128 bytes */
    TARGET = 0x3b0,     /* AEDescs, 8 bytes each */
    LIST = 0x3b8,
    ITEM = 0x3c0,
    EVENT = 0x3c8,
    REPLY = 0x3d0,
    SIGNATURE = 0x3d8,
    PART = 0x3e0,       /* Str255 */
    ICON = 0x500,       /* 1024 bytes */
    BlockSize = 0x1000  /* as the bootstrap allocates */
};
/* STATE: the guest is not looking, waits for code, runs it, is let go. */
enum { Away, Waiting, Run, Leave };

static std::mutex queueLock;
static std::deque<std::string> opening;
static std::deque<uint64_t> fronting, quitting;
static uint32_t selecting;
static std::chrono::steady_clock::time_point selectUntil;

static std::mutex appsLock;
static std::vector<BlueEmuApp> running;

/* Held by our thread while it uses the guest's memory. */
static std::mutex guestLock;
static std::atomic<uint8_t *> guest{nullptr};
static uint32_t guestSize;

/* ---- Guest memory ---- */

static void put8(uint32_t a, uint8_t v) { uint8_t *m = guest; if (m && a < guestSize) m[a] = v; }
static void put16(uint32_t a, uint16_t v) { put8(a, v >> 8); put8(a + 1, v); }
static void put32(uint32_t a, uint32_t v) { put16(a, v >> 16); put16(a + 2, v); }
static uint8_t get8(uint32_t a) { const uint8_t *m = guest; return m && a < guestSize ? m[a] : 0; }
static uint16_t get16(uint32_t a) { return (get8(a) << 8) | get8(a + 1); }
static uint32_t get32(uint32_t a) { return ((uint32_t)get16(a) << 16) | get16(a + 2); }

static void clear(uint32_t a, uint32_t n)
{
    for (uint32_t i = 0; i < n; i++)
        put8(a + i, 0);
}

static std::string pascal(uint32_t a)
{
    std::string s;
    for (unsigned i = 1; i <= get8(a); i++)
        s += (char)get8(a + i);
    return s;
}

/* ---- Running code in the guest ---- */

typedef std::vector<uint16_t> Code;

static void long_(Code &c, uint32_t v) { c.push_back(v >> 16); c.push_back(v); }

/* The word at STATE, as the guest last left it. */
static int state(uint32_t block)
{
    std::atomic_thread_fence(std::memory_order_seq_cst);
    return get16(block + STATE);
}

static void set_state(uint32_t block, int value)
{
    std::atomic_thread_fence(std::memory_order_seq_cst);
    put16(block + STATE, value);
}

static bool wait_for(uint32_t block, int wanted, int milliseconds)
{
    const auto until = std::chrono::steady_clock::now() + std::chrono::milliseconds(milliseconds);

    while (state(block) != wanted) {
        if (!guest || std::chrono::steady_clock::now() > until)
            return false;
        std::this_thread::yield();
    }
    return true;
}

/* A call by the guest; false once it has stopped waiting for calls. */
static bool alive;

static uint32_t run(uint32_t block, Code code)
{
    if (!alive)
        return 0xffffffff;
    code.push_back(0x4e75);             /* rts */
    for (size_t i = 0; i < code.size(); i++)
        put16(block + CODE + 2 * i, code[i]);
    set_state(block, Run);
    /* Long enough for a call that reads a disk. */
    alive = wait_for(block, Waiting, 5000);
    return alive ? get32(block + RESULT) : 0xffffffff;
}

/* One word or long to push, in the order of the declaration. */
struct Arg { uint32_t value; bool isLong; };
static Arg L(uint32_t v) { return { v, true }; }
static Arg W(uint32_t v) { return { v, false }; }

/* A trap with its parameters on the stack and a result of `result` bytes
   (0, 2 or 4) below them.  `d0` is its selector, or -1. */
static uint32_t toolbox(uint32_t block, uint16_t trap, int result, int d0,
                        std::initializer_list<Arg> args)
{
    Code c;

    if (result > 0)
        c.push_back(result == 2 ? 0x558f : 0x598f);     /* subq.l #result,sp */
    for (const Arg &a : args) {
        if (a.isLong) {
            c.push_back(0x2f3c);                        /* move.l #value,-(sp) */
            long_(c, a.value);
        } else {
            c.push_back(0x3f3c);                        /* move.w #value,-(sp) */
            c.push_back(a.value);
        }
    }
    if (d0 >= 0) {
        c.push_back(0x303c);                            /* move.w #selector,d0 */
        c.push_back(d0);
    }
    c.push_back(trap);
    if (result > 0)
        c.push_back(result == 2 ? 0x301f : 0x201f);     /* move (sp)+,d0 */
    const uint32_t got = run(block, c);
    return result == 2 ? got & 0xffff : got;
}

/* A trap that takes a parameter block in a0 and a selector in d0, -1 none. */
static int16_t block_trap(uint32_t block, uint16_t trap, int d0)
{
    Code c = { 0x207c };                                /* movea.l #pb,a0 */

    long_(c, block + PB);
    if (d0 >= 0) {
        c.push_back(0x7000 | d0);                       /* moveq #d0,d0 */
    }
    c.push_back(trap);
    run(block, c);
    return alive ? (int16_t)get16(block + PB + 16) : -1;        /* ioResult */
}

/* ---- Processes ---- */

enum { OSDispatch = 0xa88f, HighLevelFSDispatch = 0xaa52, Pack8 = 0xa816,
       SelectWindowTrap = 0xa91f, HFSDispatch = 0xa260 };

struct Process {
    uint32_t hi, lo, partition, size;
};

static void set_psn(uint32_t at, uint64_t id)
{
    put32(at, id >> 32);
    put32(at + 4, id);
}

static bool process_information(uint32_t block, uint32_t psn)
{
    clear(block + INFO, 60);
    put32(block + INFO, 60);
    put32(block + INFO + 4, block + PROCESS);
    put32(block + INFO + 56, block + APPSPEC);
    return toolbox(block, OSDispatch, 2, -1, { L(psn), L(block + INFO), W(0x3a) }) == 0;
}

static void set_front(uint32_t block, uint64_t id)
{
    set_psn(block + OTHER, id);
    toolbox(block, OSDispatch, 2, -1, { L(block + OTHER), W(0x3b) });
}

/* The partition of the program whose event loop we are in. */
static bool current(uint32_t block, Process &p)
{
    if (toolbox(block, OSDispatch, 2, -1, { L(block + PSN), W(0x37) }) != 0
        || !process_information(block, block + PSN))
        return false;
    p = { get32(block + PSN), get32(block + PSN + 4),
          get32(block + INFO + 28), get32(block + INFO + 32) };
    return true;
}

static bool holds(uint32_t partition, uint32_t size, uint32_t address)
{
    return address >= partition && address - partition < size;
}

/* ---- Icons ---- */

/* The colours of the guest's standard 8-bit palette. */
static uint32_t colour(uint8_t index)
{
    static const uint8_t ramp[] = { 0xee, 0xdd, 0xbb, 0xaa, 0x88, 0x77, 0x55, 0x44, 0x22, 0x11 };

    if (index < 215)
        return (uint32_t)(5 - index / 36) * 0x330000
            | (uint32_t)(5 - index / 6 % 6) * 0x3300 | (uint32_t)(5 - index % 6) * 0x33;
    if (index == 255)
        return 0;
    const uint32_t v = ramp[(index - 215) % 10];
    switch ((index - 215) / 10) {
    case 0: return v << 16;
    case 1: return v << 8;
    case 2: return v;
    }
    return v * 0x010101;
}

/* The icon the Desktop Manager has for the program's creator and type. */
static void database_icon(uint32_t block, BlueEmuApp &app, uint32_t type, uint32_t creator)
{
    clear(block + PB, 128);
    put16(block + PB + 22, get16(block + APPSPEC));                 /* ioVRefNum */
    if (block_trap(block, HFSDispatch, 0x20) != 0)                  /* PBDTGetPath */
        return;
    const uint16_t database = get16(block + PB + 24);

    auto get = [&](int kind, uint32_t size) {
        clear(block + PB, 128);
        put16(block + PB + 24, database);
        put32(block + PB + 32, block + ICON);
        put32(block + PB + 36, size);
        put8(block + PB + 45, kind);
        put32(block + PB + 52, creator);
        put32(block + PB + 56, type);
        return block_trap(block, HFSDispatch, 0x23) == 0;           /* PBDTGetIcon */
    };
    /* The black and white icon with its mask, which every icon has. */
    if (!get(1, 256))
        return;
    uint8_t bits[256];
    for (int i = 0; i < 256; i++)
        bits[i] = get8(block + ICON + i);
    const bool colours = get(3, 1024);

    for (int i = 0; i < 1024; i++) {
        const int bit = 0x80 >> (i % 8);
        app.icon[i] = !(bits[128 + i / 8] & bit) ? 0
            : 0xff000000 | (colours ? colour(get8(block + ICON + i))
                                    : (bits[i / 8] & bit) ? 0 : 0xffffff);
    }
    app.iconSize = 32;
}

/* The program's file as "Volume:Folder:Name", for opening it another time. */
static void read_path(uint32_t block, BlueEmuApp &app)
{
    const uint16_t volume = get16(block + APPSPEC);
    uint32_t id = get32(block + APPSPEC + 2);
    std::string path = pascal(block + APPSPEC + 6);

    /* Up to the root directory (2), whose name is the volume's. */
    for (int depth = 0; depth < 32; depth++) {
        clear(block + PB, 108);
        put32(block + PB + 18, block + PART);       /* ioNamePtr */
        put16(block + PB + 22, volume);
        put16(block + PB + 28, 0xffff);             /* the directory itself */
        put32(block + PB + 48, id);
        if (block_trap(block, HFSDispatch, 0x09) != 0)              /* PBGetCatInfo */
            return;
        path = pascal(block + PART) + ":" + path;
        if (id == 2) {
            if (path.size() < sizeof(app.path))
                memcpy(app.path, path.c_str(), path.size() + 1);
            return;
        }
        id = get32(block + PB + 100);
    }
}

static void list_programs(uint32_t block)
{
    static std::map<uint64_t, BlueEmuApp> known;
    std::map<uint64_t, BlueEmuApp> kept;
    std::vector<BlueEmuApp> now;

    clear(block + PSN, 8);              /* from the first one */
    while (now.size() < BlueEmuAppMax
           && toolbox(block, OSDispatch, 2, -1, { L(block + PSN), W(0x38) }) == 0) {
        if (!process_information(block, block + PSN))
            continue;
        if (get32(block + INFO + 24) & 0x400)       /* only in the background */
            continue;
        const uint64_t id = (uint64_t)get32(block + PSN) << 32 | get32(block + PSN + 4);
        auto found = known.find(id);
        static BlueEmuApp app;
        if (found != known.end()) {
            app = found->second;
        } else {
            memset(&app, 0, sizeof(app));
            app.id = id;
            const std::string name = pascal(block + PROCESS);
            memcpy(app.name, name.data(), std::min(name.size(), sizeof(app.name) - 1));
            const uint32_t type = get32(block + INFO + 16), creator = get32(block + INFO + 20);
            app.finder = type == 0x464e4452;        /* 'FNDR' */
            app.partition = get32(block + INFO + 28);
            app.partitionSize = get32(block + INFO + 32);
            read_path(block, app);
            database_icon(block, app, type, creator);
        }
        if (!alive)
            return;
        kept[id] = app;
        now.push_back(app);
    }
    known.swap(kept);
    std::lock_guard<std::mutex> hold(appsLock);
    running.swap(now);
}

/* ---- Apple events ---- */

/* 'aevt'/`what` to the application `target` describes, with `direct` as its
   direct object, or none. */
static int send(uint32_t block, uint32_t what, uint32_t direct)
{
    const uint32_t event = block + EVENT, reply = block + REPLY;
    /* AECreateAppleEvent */
    int error = toolbox(block, Pack8, 2, 0x0b14, { L(0x61657674), L(what),
        L(block + TARGET), W(0xffff), L(0), L(event) });

    if (error == 0 && direct != 0)          /* AEPutParamDesc(keyDirectObject) */
        error = toolbox(block, Pack8, 2, 0x0610, { L(event), L(0x2d2d2d2d), L(direct) });
    if (error == 0)                         /* AESend, no reply */
        error = toolbox(block, Pack8, 2, 0x0d17, { L(event), L(reply), L(1), W(0),
            L(0xffffffff), L(0), L(0) });
    if (get32(event + 4) != 0)              /* AEDisposeDesc */
        toolbox(block, Pack8, 2, 0x0204, { L(event) });
    return error;
}

static void quit_program(uint32_t block, uint64_t id)
{
    clear(block + TARGET, 48);
    set_psn(block + OTHER, id);
    /* AECreateDesc(typeProcessSerialNumber) */
    if (toolbox(block, Pack8, 2, 0x0825, { L(0x70736e20), L(block + OTHER), L(8),
                                           L(block + TARGET) }) != 0)
        return;
    send(block, 0x71756974, 0);             /* 'quit' */
    toolbox(block, Pack8, 2, 0x0204, { L(block + TARGET) });
}

/* An "open documents" event to the Finder, as if the user had opened the item
   on its desktop. */
static int open_path(uint32_t block, const std::string &path)
{
    put8(block + NAME, path.size());
    for (size_t i = 0; i < path.size(); i++)
        put8(block + NAME + 1 + i, path[i]);
    /* FSMakeFSSpec */
    int error = toolbox(block, HighLevelFSDispatch, 2, 1,
                        { W(0), L(0), L(block + NAME), L(block + SPEC) });
    if (error != 0)
        return (int16_t)error;

    const uint32_t target = block + TARGET, list = block + LIST, item = block + ITEM;
    clear(target, 48);
    put32(block + SIGNATURE, 0x4d414353);   /* 'MACS' */
    error = toolbox(block, Pack8, 2, 0x0825, { L(0x7369676e), L(block + SIGNATURE), L(4), L(target) });
    if (error == 0)                         /* AECreateList */
        error = toolbox(block, Pack8, 2, 0x0706, { L(0), L(0), W(0), L(list) });
    if (error == 0)                         /* AECreateDesc(typeFSS) */
        error = toolbox(block, Pack8, 2, 0x0825, { L(0x66737320), L(block + SPEC), L(70), L(item) });
    if (error == 0)                         /* AEPutDesc */
        error = toolbox(block, Pack8, 2, 0x0609, { L(list), L(0), L(item) });
    if (error == 0)
        error = send(block, 0x6f646f63, list);      /* 'odoc' */
    for (uint32_t made : { target, list, item })
        if (get32(made + 4) != 0)
            toolbox(block, Pack8, 2, 0x0204, { L(made) });
    return (int16_t)error;
}

/* ---- What is waiting to be done ---- */

static void serve(uint32_t block, bool programs)
{
    static int tries;
    uint32_t window;
    std::string path;
    std::deque<uint64_t> front, quit;

    {
        std::lock_guard<std::mutex> hold(queueLock);
        if (selecting && std::chrono::steady_clock::now() > selectUntil)
            selecting = 0;
        window = selecting;
        front.swap(fronting);
        quit.swap(quitting);
        if (!opening.empty()) {
            path = opening.front();
            opening.pop_front();
        }
    }
    for (uint64_t id : quit)
        quit_program(block, id);
    if (!front.empty())
        set_front(block, front.back());

    if (window) {
        Process here;
        const Process *owner = nullptr;
        static Process other;
        std::vector<BlueEmuApp> apps;
        {
            std::lock_guard<std::mutex> hold(appsLock);
            apps = running;
        }
        for (const BlueEmuApp &app : apps)
            if (holds(app.partition, app.partitionSize, window)) {
                other = { (uint32_t)(app.id >> 32), (uint32_t)app.id,
                          app.partition, app.partitionSize };
                owner = &other;
            }
        if (current(block, here)) {
            /* Only the program a window belongs to may select it. */
            if (!owner || holds(here.partition, here.size, window)) {
                toolbox(block, SelectWindowTrap, 0, -1, { L(window) });
                std::lock_guard<std::mutex> hold(queueLock);
                if (selecting == window)
                    selecting = 0;
            } else {
                set_front(block, (uint64_t)owner->hi << 32 | owner->lo);
            }
        }
    }

    if (!path.empty()) {
        const int error = open_path(block, path);
        /* The volumes are mounted a little after the Finder first runs. */
        if (error == -35 && tries < 30) {       /* nsvErr */
            tries++;
            std::lock_guard<std::mutex> hold(queueLock);
            opening.push_front(path);
        } else {
            tries = 0;
            if (error != 0)
                fprintf(stderr, "Blue: could not open '%s' (Mac OS error %d)\n",
                        path.c_str(), error);
        }
    }

    if (programs)
        list_programs(block);
}

/* ---- Getting in ---- */

/* The filter.  Every program's event loop goes through it, so it does nothing
   but look at WORK unless there is some. */
static Code filter(uint32_t block, uint32_t before)
{
    Code c;
    auto abs = [&](uint16_t op, uint32_t at) { c.push_back(op); long_(c, block + at); };
    auto immediate = [&](uint16_t op, uint16_t v, uint32_t at) {
        c.push_back(op);
        c.push_back(v);
        long_(c, block + at);
    };
    auto branch = [&](uint16_t op) { c.push_back(op); return c.size() - 1; };
    auto to = [&](size_t from, size_t target) {
        c[from] = (c[from] & 0xff00) | (uint8_t)((target - from - 1) * 2);
    };
    auto timeout = [&]() { c.push_back(0x2e3c); long_(c, 0x00400000); };   /* move.l #,d7 */

    abs(0x4a79, WORK);                          /* tst.w WORK */
    const size_t idle = branch(0x6700);
    c.push_back(0x48e7); c.push_back(0xfffe);   /* movem.l d0-d7/a0-a6,-(sp) */
    immediate(0x33fc, Waiting, STATE);
    timeout();
    const size_t loop = c.size();
    abs(0x3039, STATE);                         /* move.w STATE,d0 */
    c.push_back(0x0c40); c.push_back(Run);      /* cmpi.w */
    const size_t isRun = branch(0x6700);
    c.push_back(0x0c40); c.push_back(Leave);
    const size_t isLeave = branch(0x6700);
    c.push_back(0x5387);                        /* subq.l #1,d7 */
    to(branch(0x6600), loop);
    const size_t gaveUp = branch(0x6000);
    to(isRun, c.size());
    c.push_back(0xa0bd);                        /* _FlushCodeCache */
    abs(0x4eb9, CODE);                          /* jsr CODE */
    abs(0x23c0, RESULT);                        /* move.l d0,RESULT */
    immediate(0x33fc, Waiting, STATE);
    timeout();
    to(branch(0x6000), loop);
    to(isLeave, c.size());
    to(gaveUp, c.size());
    abs(0x4279, STATE);                         /* clr.w */
    abs(0x4279, WORK);
    c.push_back(0x4cdf); c.push_back(0x7fff);   /* movem.l (sp)+,d0-d7/a0-a6 */
    to(idle, c.size());
    if (before != 0) {
        c.push_back(0x4ef9);                    /* jmp before */
        long_(c, before);
    } else {
        c.push_back(0x4e75);
    }
    return c;
}

/* Puts our filter into a block of its own.  The block is allocated by twelve
   bytes of code put for a moment where applications may keep anything; they
   leave its address where the Window Manager keeps a window to ignore. */
static uint32_t install(void)
{
    static const uint16_t bootstrap[] = {
        0x7010,                 /* moveq    #16,d0 */
        0xe188,                 /* lsl.l    #8,d0       BlockSize */
        0xa71e,                 /* _NewPtrSysClear */
        0x21c8, GhostWindow,    /* move.l   a0,GhostWindow */
        0x4e75                  /* rts */
    };
    const uint32_t before = get32(jGNEFilter), ghost = get32(GhostWindow);
    uint16_t scratch[6];

    for (int i = 0; i < 6; i++) {
        scratch[i] = get16(ApplScratch + 2 * i);
        put16(ApplScratch + 2 * i, bootstrap[i]);
    }
    std::atomic_thread_fence(std::memory_order_seq_cst);
    put32(jGNEFilter, ApplScratch);

    uint32_t block = 0;
    for (int i = 0; i < 2000 && guest && !block; i++) {
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
        if (get32(GhostWindow) != ghost)
            block = get32(GhostWindow) & 0x7fffffff;
    }
    put32(jGNEFilter, before);
    put32(GhostWindow, ghost);
    std::this_thread::sleep_for(std::chrono::milliseconds(50));
    for (int i = 0; i < 6; i++)
        put16(ApplScratch + 2 * i, scratch[i]);
    if (block < 0x1000 || block >= guestSize - BlockSize)
        return 0;
    const Code code = filter(block, before);
    for (size_t i = 0; i < code.size(); i++)
        put16(block + FILTER + 2 * i, code[i]);
    std::atomic_thread_fence(std::memory_order_seq_cst);
    put32(jGNEFilter, block + FILTER);
    return block;
}

/* The Finder has its menus, so the system and its extensions, which set the
   filter as they load, are done. */
static bool finder_up(void)
{
    if (pascal(CurApName) != "Finder")
        return false;
    const uint32_t list = get32(MenuList) & 0x7fffffff;
    const uint32_t menus = list ? get32(list) & 0x7fffffff : 0;
    return menus != 0 && get16(menus) != 0;
}

static void serve_guest(const uint8_t *memory)
{
    uint32_t block = 0, since = 0, listed = 0;

    for (;;) {
        std::this_thread::sleep_for(std::chrono::milliseconds(5));
        std::lock_guard<std::mutex> hold(guestLock);
        if (guest != memory)
            return;
        const uint32_t ticks = get32(Ticks);
        if (!block) {
            if (!finder_up()) {
                since = 0;
                continue;
            }
            if (!since)
                since = ticks | 1;
            /* Two seconds for the Finder to finish starting. */
            if (ticks - since < 120)
                continue;
            block = install();
            if (!block)
                since = 0;
            continue;
        }
        const bool programs = ticks - listed >= 60;
        bool wanted;
        {
            std::lock_guard<std::mutex> queue(queueLock);
            wanted = programs || selecting || !opening.empty() || !fronting.empty()
                || !quitting.empty();
        }
        if (!wanted)
            continue;
        put16(block + WORK, 1);
        /* Until some program fetches an event. */
        if (!wait_for(block, Waiting, 100))
            continue;
        alive = true;
        if (programs)
            listed = ticks;
        serve(block, programs);
        if (alive) {
            put16(block + WORK, 0);
            set_state(block, Leave);
            wait_for(block, Away, 100);
        }
    }
}

void BlueGuestStart(uint8_t *memory, uint32_t size)
{
    guestSize = size;
    guest = memory;
    std::thread(serve_guest, memory).detach();
}

void BlueGuestStop(void)
{
    guest = nullptr;
    /* Until the thread has let go of the memory. */
    std::lock_guard<std::mutex> hold(guestLock);
    std::lock_guard<std::mutex> queue(queueLock);
    selecting = 0;
}

/* ---- The calls Blue makes ---- */

void BlueEmuSelectWindow(uint32_t address, uint32_t)
{
    std::lock_guard<std::mutex> hold(queueLock);
    selecting = address;
    selectUntil = std::chrono::steady_clock::now() + std::chrono::seconds(3);
}

void BlueEmuOpen(const char *macPath)
{
    if (macPath == NULL || macPath[0] == 0)
        return;
    std::lock_guard<std::mutex> hold(queueLock);
    opening.push_back(std::string(macPath).substr(0, 255));
}

int BlueEmuApps(BlueEmuApp *out, int max)
{
    std::lock_guard<std::mutex> hold(appsLock);
    const int n = std::min<int>(running.size(), max);
    if (n > 0)
        memcpy(out, running.data(), n * sizeof(BlueEmuApp));
    return n;
}

void BlueEmuFrontApp(uint64_t id)
{
    std::lock_guard<std::mutex> hold(queueLock);
    fronting.push_back(id);
}

void BlueEmuQuitApp(uint64_t id)
{
    std::lock_guard<std::mutex> hold(queueLock);
    quitting.push_back(id);
}
