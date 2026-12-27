/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The calls of BlueEmu.h for Executor.  Executor publishes its screen, windows
 * and running program; guest memory is read out of its process.  Opening a
 * file from Blue does nothing.
 */

#include "BlueEmu.h"
#include "blue_shm.h"
#include "client.h"

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/uio.h>
#include <sys/wait.h>
#include <unistd.h>

#include <algorithm>
#include <mutex>
#include <string>
#include <vector>

extern char **environ;

static std::string program, shared, disks;
static int screenWidth = 800, screenHeight = 600;
static pid_t child = -1;
static int input = -1;
/* Set once the child is gone: whether it failed. */
static bool failed;
static BlueShared *memory;
static std::mutex frameLock, inputLock;
static std::vector<uint32_t> frame;
static uint32_t frameSerial;
static int frameWidth, frameHeight;
/* The windows as last read, and their pixels. */
struct Windows
{
    uint32_t count;
    BlueSharedWindow window[BlueWindowMax];
};
static Windows windows;
static std::vector<uint32_t> pool;

void BlueExecutorConfigure(const char *path, const char *sharedFolder,
                           const char *diskImages, int width, int height)
{
    program = path;
    shared = sharedFolder;
    disks = diskImages;
    screenWidth = width;
    screenHeight = height;
}

static void send(int type, int a = 0, int b = 0)
{
    BlueMessage message = { type, a, b };
    std::lock_guard<std::mutex> lock(inputLock);

    /* Never wait for a guest that is not listening. */
    if(input >= 0)
        (void)::send(input, &message, sizeof(message), MSG_NOSIGNAL | MSG_DONTWAIT);
}

int BlueEmuStart(const char *vmdir)
{
    if(child > 0)
        return 1;

    size_t size = BlueSharedSize(screenWidth, screenHeight);
    int memoryFD = memfd_create("blue-executor", MFD_CLOEXEC);
    int sockets[2];

    if(memoryFD < 0 || ftruncate(memoryFD, size) != 0
       || socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, sockets) != 0)
        return 0;
    void *map = mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_SHARED, memoryFD, 0);
    if(map == MAP_FAILED)
        return 0;
    memory = static_cast<BlueShared *>(map);
    memory->maxWidth = screenWidth;
    memory->maxHeight = screenHeight;

    /* Executor keeps its files under HOME, which stays the user's own for the
       sharing; they are pointed to their places under "vmdir" instead. */
    std::vector<std::string> env;
    for(char **e = environ; *e; e++)
    {
        static const char *const ours[] = { "BLUE_SHARED=", "BLUE_SYSTEM=", "Configuration=", "SystemFolder=",
            "ExecutorDirectoryMap=", "MacVolumes=", "OffsetFile=", "PrintersIni=",
            "PrintDef=", "EXECUTOR_DBG_INIT=" };
        bool drop = false;
        for(const char *name : ours)
            drop = drop || strncmp(*e, name, strlen(name)) == 0;
        if(!drop)
            env.push_back(*e);
    }
    static const char *const places[][2] = {
        { "Configuration", "Configuration" },
        { "SystemFolder", "System Folder" },
        { "ExecutorDirectoryMap", "cnidmap1" },
        { "MacVolumes", "images" },
        { "OffsetFile", "offset_file" },
        { "PrintersIni", "printers.ini" },
        { "PrintDef", "printdef.ini" },
    };
    for(const auto &place : places)
    {
        std::string entry = std::string(place[0]) + "=" + vmdir
                            + "/.executor/" + place[1];
        /* MacVolumes is a list: Executor mounts each as it starts. */
        if(!disks.empty() && strcmp(place[0], "MacVolumes") == 0)
            entry += ":" + disks;
        env.push_back(entry);
    }
    env.push_back(std::string("BLUE_SYSTEM=") + vmdir);
    env.push_back("BLUE_SHARED=" + shared);
    /* Go on where Executor's debugger would stop for a command. */
    env.push_back("EXECUTOR_DBG_INIT=on * \"x\"");

    std::string size_ = std::to_string(screenWidth) + "x" + std::to_string(screenHeight);
    std::vector<std::string> args = { program, "--size", size_ };
    std::vector<char *> argv, envp;
    for(auto &s : args)
        argv.push_back(&s[0]);
    for(auto &s : env)
        envp.push_back(&s[0]);
    argv.push_back(nullptr);
    envp.push_back(nullptr);

    /* Clear of the numbers they are to have in the child. */
    int childSocket = fcntl(sockets[1], F_DUPFD_CLOEXEC, 10);
    int childMemory = fcntl(memoryFD, F_DUPFD_CLOEXEC, 10);
    std::string log = std::string(vmdir) + "/executor.log";

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_adddup2(&actions, childSocket, BLUE_SOCKET_FD);
    posix_spawn_file_actions_adddup2(&actions, childMemory, BLUE_MEMORY_FD);
    /* End of file for Executor's debugger, which then goes on. */
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&actions, 1, log.c_str(),
                                     O_WRONLY | O_CREAT | O_TRUNC, 0644);
    posix_spawn_file_actions_adddup2(&actions, 1, 2);
    int error = posix_spawn(&child, program.c_str(), &actions, nullptr,
                            argv.data(), envp.data());
    posix_spawn_file_actions_destroy(&actions);

    close(childSocket);
    close(childMemory);
    close(sockets[1]);
    close(memoryFD);
    if(error != 0)
    {
        close(sockets[0]);
        child = -1;
        return 0;
    }
    input = sockets[0];
    return 1;
}

int BlueEmuCrashed(void)
{
    return failed;
}

int BlueEmuRunning(void)
{
    if(input < 0)
        return 0;

    char byte;
    ssize_t n = recv(input, &byte, 1, MSG_DONTWAIT);

    if(n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR))
    {
        int status = 0;

        close(input);
        input = -1;
        failed = waitpid(child, &status, 0) == child
            && !(WIFEXITED(status) && WEXITSTATUS(status) == 0);
        return 0;
    }
    return 1;
}

void BlueExecutorQuit(void)
{
    if(!BlueEmuRunning())
        return;
    BlueEmuSetPaused(0);
    send(BlueQuit);
    for(int i = 0; i < 50 && BlueEmuRunning(); i++)
        usleep(100000);
    if(BlueEmuRunning())
        kill(child, SIGKILL);
    waitpid(child, nullptr, 0);
}

uint32_t BlueEmuSerial(void)
{
    return memory ? memory->serial.load() : 0;
}

/* Copies what Executor published under "sequence", if it can be had whole. */
template <typename Read>
static bool readWhole(std::atomic<uint32_t> &sequence, Read read)
{
    for(int tries = 0; tries < 20; tries++)
    {
        uint32_t before = sequence.load(std::memory_order_acquire);

        if(before & 1)
        {
            usleep(1000);
            continue;
        }
        read();
        std::atomic_thread_fence(std::memory_order_acquire);
        if(sequence.load() == before)
            return true;
    }
    return false;
}

static void readWindows(void)
{
    BlueSharedWindows *from = BlueWindowList(memory);
    size_t room = BluePoolPixels(screenWidth, screenHeight);
    static Windows now;
    static std::vector<uint32_t> pixels;

    bool whole = readWhole(from->sequence, [&] {
        size_t used = 0;

        now.count = std::min(from->count, (uint32_t)BlueWindowMax);
        memcpy(now.window, from->window, now.count * sizeof(BlueSharedWindow));
        for(uint32_t i = 0; i < now.count; i++)
        {
            const BlueSharedWindow &w = now.window[i];
            size_t end = (size_t)w.offset + (size_t)std::max(w.w, 0) * std::max(w.h, 0);

            if(w.w <= 0 || w.h <= 0 || end > room)
                now.count = i;
            else
                used = std::max(used, end);
        }
        pixels.assign(BluePool(memory), BluePool(memory) + used);
    });
    if(whole)
    {
        windows = now;
        pool.swap(pixels);
    }
}

void BlueEmuLock(void)
{
    frameLock.lock();
    if(!memory)
        return;

    /* Taken before anything is read: what comes meanwhile is read next
       time. */
    uint32_t serial = memory->serial.load();

    if(serial == frameSerial)
        return;
    readWindows();
    for(int tries = 0; tries < 20; tries++)
    {
        uint32_t before = memory->sequence.load(std::memory_order_acquire);

        if(before & 1)
        {
            usleep(1000);
            continue;
        }
        uint32_t width = std::min(memory->width, memory->maxWidth);
        uint32_t height = std::min(memory->height, memory->maxHeight);

        frame.assign(BluePixels(memory), BluePixels(memory) + (size_t)width * height);
        std::atomic_thread_fence(std::memory_order_acquire);
        if(memory->sequence.load() == before)
        {
            frameSerial = serial;
            frameWidth = width;
            frameHeight = height;
            return;
        }
    }
}

void BlueEmuUnlock(void)
{
    frameLock.unlock();
}

const uint32_t *BlueEmuScreen(int *width, int *height)
{
    if(frame.empty())
        return nullptr;
    *width = frameWidth;
    *height = frameHeight;
    return frame.data();
}

void BlueEmuMouseMove(int x, int y)
{
    send(BlueMouseMove, x, y);
}

void BlueEmuMouseButton(int down)
{
    send(BlueMouseButton, down);
}

void BlueEmuKey(int macKeyCode, int down)
{
    send(BlueKey, macKeyCode, down);
}

uint32_t BlueEmuClipboardSerial(void)
{
    return memory ? memory->guestSerial.load() : 0;
}

uint32_t BlueEmuClipboard(char *out, uint32_t max)
{
    if(!memory)
        return 0;

    uint32_t before = memory->guestSequence.load(std::memory_order_acquire);
    uint32_t length = std::min(std::min(memory->guestLength, max), (uint32_t)BlueClipMax);

    memcpy(out, memory->guestClip, length);
    std::atomic_thread_fence(std::memory_order_acquire);
    return (before & 1) || memory->guestSequence.load() != before ? 0 : length;
}

void BlueEmuSetClipboard(const char *text, uint32_t length)
{
    if(!memory)
        return;
    length = std::min(length, (uint32_t)BlueClipMax);
    memory->hostSequence.fetch_add(1);
    memcpy(memory->hostClip, text, length);
    memory->hostLength = length;
    memory->hostSequence.fetch_add(1, std::memory_order_release);
    memory->hostSerial.fetch_add(1);
    send(BlueClipChanged);
}

void BlueEmuSetPaused(int paused)
{
    if(child > 0 && BlueEmuRunning())
        kill(child, paused ? SIGSTOP : SIGCONT);
}

int BlueEmuWindows(BlueEmuWindow *out, int max)
{
    int n = std::min<int>(windows.count, max);
    uint32_t layer = 0;

    if(memory)
        layer = BlueWindowList(memory)->partition;
    for(int i = 0; i < n; i++)
    {
        const BlueSharedWindow &w = windows.window[i];
        BlueEmuWindow &to = out[i];

        to.address = w.address;
        to.layer = layer;
        to.x = w.x;
        to.y = w.y;
        to.w = w.w;
        to.h = w.h;
        to.contentTop = w.contentTop;
        to.hilited = w.hilited;
        to.floating = w.floating;
        memcpy(to.title, w.title, sizeof(to.title));
        to.title[sizeof(to.title) - 1] = 0;
    }
    return n;
}

const uint32_t *BlueEmuWindowPixels(uint32_t address, int *w, int *h, uint32_t *version)
{
    for(uint32_t i = 0; i < windows.count; i++)
    {
        const BlueSharedWindow &window = windows.window[i];

        if(window.address == address)
        {
            *w = window.w;
            *h = window.h;
            *version = window.version;
            return pool.data() + window.offset;
        }
    }
    return nullptr;
}

void BlueEmuSelectWindow(uint32_t address, uint32_t)
{
    send(BlueSelectWindow, address);
}

void BlueEmuOpen(const char *) {}

/* Out of Executor's process, which is Blue's own child. */
int BlueEmuPeek(uint32_t address, void *out, uint32_t length)
{
    if(!memory || child <= 0)
        return 0;

    BlueSharedWindows *ranges = BlueWindowList(memory);
    int range = address >> 30;
    uint64_t within = address & 0x3FFFFFFF;

    if(within + length > ranges->size[range])
        return 0;

    iovec local = { out, length };
    iovec remote = { reinterpret_cast<void *>(address + ranges->offset[range]), length };

    return process_vm_readv(child, &local, 1, &remote, 1, 0) == (ssize_t)length;
}

/* Executor runs one program at a time. */
int BlueEmuApps(BlueEmuApp *out, int max)
{
    if(!memory || max < 1 || input < 0)
        return 0;

    BlueSharedWindows *from = BlueWindowList(memory);
    bool whole = readWhole(from->sequence, [&] {
        out->id = from->id;
        memcpy(out->name, from->name, sizeof(out->name));
        out->name[sizeof(out->name) - 1] = 0;
        out->finder = from->finder;
        out->partition = from->partition;
        out->partitionSize = from->partitionSize;
        out->path[0] = 0;
        out->iconSize = std::min<int>(std::max<int>(from->iconSize, 0), BlueIconSide);
        memcpy(out->icon, from->icon, (size_t)out->iconSize * out->iconSize * 4);
    });
    return whole && out->id != 0;
}

/* It is always in front. */
void BlueEmuFrontApp(uint64_t) {}

/* Command-Q, as the program's own menu would. */
void BlueEmuQuitApp(uint64_t)
{
    enum { Command = 0x37, Q = 0x0C };

    send(BlueKey, Command, 1);
    send(BlueKey, Q, 1);
    send(BlueKey, Q, 0);
    send(BlueKey, Command, 0);
}

#define BLUE_EMU_CRASHED
#include "BlueEmuAPI.cpp"
