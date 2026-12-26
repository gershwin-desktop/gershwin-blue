/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The calls of BlueEmu.h for Executor, which shows its guest as one screen:
 * those about guest windows, files and memory do nothing.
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
#include <sys/wait.h>
#include <unistd.h>

#include <algorithm>
#include <mutex>
#include <string>
#include <vector>

extern char **environ;

static std::string program, shared;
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

void BlueExecutorConfigure(const char *path, const char *sharedFolder,
                           int width, int height)
{
    program = path;
    shared = sharedFolder;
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

    size_t size = sizeof(BlueShared) + (size_t)screenWidth * screenHeight * 4;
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
        env.push_back(std::string(place[0]) + "=" + vmdir + "/.executor/"
                      + place[1]);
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

void BlueEmuLock(void)
{
    frameLock.lock();
    if(!memory || memory->serial.load() == frameSerial)
        return;
    for(int tries = 0; tries < 20; tries++)
    {
        uint32_t before = memory->sequence.load(std::memory_order_acquire);

        if(before & 1)
        {
            usleep(1000);
            continue;
        }
        uint32_t serial = memory->serial.load();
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

int BlueEmuWindows(BlueEmuWindow *, int) { return 0; }
const uint32_t *BlueEmuWindowPixels(uint32_t, int *, int *, uint32_t *) { return nullptr; }
void BlueEmuSelectWindow(uint32_t, uint32_t) {}
void BlueEmuOpen(const char *) {}
int BlueEmuPeek(uint32_t, void *, uint32_t) { return 0; }

#define BLUE_EMU_CRASHED
#include "BlueEmuAPI.cpp"
