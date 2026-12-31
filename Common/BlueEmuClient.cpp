/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The calls of BlueEmu.h on Blue's side, for a backend whose emulator is a
 * process of its own: Resources/blue-emulator in the bundle this is built
 * into.  No emulator code is linked with this file.
 */

#include "BlueEmuIPC.h"

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/uio.h>
#include <sys/wait.h>
#include <unistd.h>

#include <mutex>
#include <string>

extern char **environ;

static pid_t child = -1;
static int link_ = -1;
/* Set once the child is gone: whether it failed. */
static bool failed;
static BlueShared *memory;
/* Held around the socket: an answer belongs to whoever asked. */
static std::mutex channel;

static void post(int type, int a = 0, int b = 0, const char *data = nullptr,
                 uint32_t length = 0, int flags = 0)
{
  struct
  {
    BlueMessage head;
    char data[BluePathMax];
  } message = { { type, a, b, length }, {} };
  std::lock_guard<std::mutex> lock(channel);

  if (link_ < 0 || length > sizeof(message.data))
    {
      return;
    }
  if (length)
    {
      memcpy(message.data, data, length);
    }
  (void)send(link_, &message, sizeof(message.head) + length,
             MSG_NOSIGNAL | flags);
}

/* The emulator program beside the bundle this code is in. */
static std::string program()
{
  Dl_info info;

  if (!dladdr((const void *)&program, &info) || !info.dli_fname)
    {
      return "";
    }
  std::string path = info.dli_fname;

  return path.substr(0, path.rfind('/')) + "/Resources/blue-emulator";
}

int BlueEmuStart(const char *vmdir)
{
  if (child > 0)
    {
      return 1;
    }

  int file = memfd_create("blue-emulator", MFD_CLOEXEC);
  int sockets[2];

  if (file < 0 || ftruncate(file, BlueSharedSize) != 0
      || socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sockets) != 0)
    {
      return 0;
    }
  void *map = mmap(nullptr, BlueSharedSize, PROT_READ | PROT_WRITE,
                   MAP_SHARED, file, 0);
  if (map == MAP_FAILED)
    {
      return 0;
    }
  memory = static_cast<BlueShared *>(map);
  memory->ranges = -1;
  pthread_mutexattr_t shared;
  pthread_mutexattr_init(&shared);
  pthread_mutexattr_setpshared(&shared, PTHREAD_PROCESS_SHARED);
  pthread_mutexattr_setrobust(&shared, PTHREAD_MUTEX_ROBUST);
  pthread_mutex_init(&memory->lock, &shared);
  pthread_mutexattr_destroy(&shared);

  /* Clear of the numbers they are to have in the child. */
  int childSocket = fcntl(sockets[1], F_DUPFD_CLOEXEC, 10);
  int childMemory = fcntl(file, F_DUPFD_CLOEXEC, 10);
  std::string path = program(), folder = vmdir;
  char *argv[] = { &path[0], &folder[0], nullptr };
  posix_spawn_file_actions_t actions;

  posix_spawn_file_actions_init(&actions);
  posix_spawn_file_actions_adddup2(&actions, childSocket, BlueSocketFD);
  posix_spawn_file_actions_adddup2(&actions, childMemory, BlueMemoryFD);
  posix_spawn_file_actions_addclosefrom_np(&actions, BlueMemoryFD + 1);
  int error = posix_spawn(&child, path.c_str(), &actions, nullptr, argv,
                          environ);
  posix_spawn_file_actions_destroy(&actions);
  close(childSocket);
  close(childMemory);
  close(sockets[1]);
  close(file);

  char started = 0;
  if (error != 0 || recv(sockets[0], &started, 1, 0) != 1 || !started)
    {
      close(sockets[0]);
      if (error == 0)
        {
          waitpid(child, nullptr, 0);
        }
      child = -1;
      return 0;
    }
  link_ = sockets[0];
  return 1;
}

int BlueEmuRunning(void)
{
  std::lock_guard<std::mutex> lock(channel);
  char byte;

  if (link_ < 0)
    {
      return 0;
    }
  ssize_t n = recv(link_, &byte, 1, MSG_DONTWAIT | MSG_PEEK);

  if (n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK
                 && errno != EINTR))
    {
      int status = 0;

      close(link_);
      link_ = -1;
      /* The status is not to be had when something else in the program has
         collected the child (NSTask may), so the emulator also says when the
         guest shut down. */
      pid_t got = waitpid(child, &status, 0);

      failed = !memory->shutDown.load()
        && !(got == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
      return 0;
    }
  return 1;
}

int BlueEmuCrashed(void)
{
  return failed;
}

uint32_t BlueEmuSerial(void)
{
  return memory ? memory->serial.load() : 0;
}

void BlueEmuLock(void)
{
  if (memory)
    {
      BlueSharedLock(memory);
    }
}

void BlueEmuUnlock(void)
{
  if (memory)
    {
      pthread_mutex_unlock(&memory->lock);
    }
}

const uint32_t *BlueEmuScreen(int *width, int *height)
{
  if (!memory || memory->width <= 0 || memory->height <= 0)
    {
      return nullptr;
    }
  *width = memory->width;
  *height = memory->height;
  return BlueScreenPixels(memory);
}

int BlueEmuDensity(void)
{
  return memory && memory->density > 0 ? memory->density : 1;
}

int BlueEmuWindows(BlueEmuWindow *out, int max)
{
  int n = memory ? memory->windows : 0;

  n = n < max ? n : max;
  for (int i = 0; i < n; i++)
    {
      out[i] = memory->list[i];
    }
  return n;
}

const uint32_t *BlueEmuWindowPixels(uint32_t address, int *w, int *h,
                                    uint32_t *version)
{
  for (int i = 0; memory && i < memory->windows; i++)
    {
      if (memory->list[i].address == address && memory->piece[i].w > 0)
        {
          *w = memory->piece[i].w;
          *h = memory->piece[i].h;
          *version = memory->piece[i].version;
          return reinterpret_cast<const uint32_t *>
            (BluePieces(memory) + memory->piece[i].offset);
        }
    }
  return nullptr;
}

void BlueEmuMouseMove(int x, int y)
{
  post(BlueMouseMoveMessage, x, y);
}

void BlueEmuMouseButton(int down)
{
  post(BlueMouseButtonMessage, down);
}

void BlueEmuKey(int macKeyCode, int down)
{
  post(BlueKeyMessage, macKeyCode, down);
}

void BlueEmuSelectWindow(uint32_t address, uint32_t layer)
{
  post(BlueSelectWindowMessage, address, layer);
}

void BlueEmuOpen(const char *macPath)
{
  post(BlueOpenMessage, 0, 0, macPath, strlen(macPath) + 1);
}

void BlueEmuOpenIn(uint64_t id, const char *macPath)
{
  post(BlueOpenInMessage, id >> 32, (uint32_t)id, macPath,
       strlen(macPath) + 1);
}

uint32_t BlueEmuHeartbeat(void)
{
  return memory ? memory->heartbeat.load() : 0;
}

int BlueEmuBusy(void)
{
  struct timespec now;

  if (!memory || link_ < 0 || memory->busyAt.load() == 0)
    {
      return 0;
    }
  clock_gettime(CLOCK_MONOTONIC, &now);
  return now.tv_sec - memory->busyAt.load() < 30;
}

/* BlueEmuRunning() notices and collects it. */
void BlueEmuKill(void)
{
  if (child > 0 && link_ >= 0)
    {
      kill(child, SIGKILL);
      waitpid(child, nullptr, 0);
    }
}

uint32_t BlueEmuClipboardSerial(void)
{
  return memory ? memory->guestClipSerial.load() : 0;
}

uint32_t BlueEmuClipboard(char *out, uint32_t max)
{
  if (!memory)
    {
      return 0;
    }
  BlueSharedLock(memory);
  uint32_t length = memory->guestClipLength < max ? memory->guestClipLength : max;

  memcpy(out, memory->guestClip, length);
  pthread_mutex_unlock(&memory->lock);
  return length;
}

void BlueEmuSetClipboard(const char *text, uint32_t length)
{
  if (!memory)
    {
      return;
    }
  length = length < (uint32_t)BlueClipMax ? length : (uint32_t)BlueClipMax;
  BlueSharedLock(memory);
  memcpy(memory->hostClip, text, length);
  memory->hostClipLength = length;
  pthread_mutex_unlock(&memory->lock);
  post(BlueClipboardMessage);
}

void BlueEmuSetPaused(int paused)
{
  post(BluePausedMessage, paused);
}

void BlueEmuSetMuted(int muted)
{
  post(BlueMutedMessage, muted);
}

/* None with an emulator that cannot tell. */
int BlueEmuApps(BlueEmuApp *out, int max)
{
  if (!memory || link_ < 0)
    {
      return 0;
    }
  BlueSharedLock(memory);
  int n = memory->apps < max ? memory->apps : max;

  if (n > 0)
    {
      memcpy(out, memory->app, n * sizeof(BlueEmuApp));
    }
  pthread_mutex_unlock(&memory->lock);
  return n;
}

void BlueEmuFrontApp(uint64_t id)
{
  post(BlueFrontAppMessage, id >> 32, (uint32_t)id);
}

void BlueEmuQuitApp(uint64_t id)
{
  post(BlueQuitAppMessage, id >> 32, (uint32_t)id);
}

int BlueEmuCursorImage(BlueEmuCursor *out)
{
  if (!memory || link_ < 0 || memory->cursor.serial == 0)
    {
      return 0;
    }
  BlueSharedLock(memory);
  *out = memory->cursor;
  pthread_mutex_unlock(&memory->lock);
  return 1;
}

uint32_t BlueEmuScrap(uint8_t *out, uint32_t max)
{
  if (!memory)
    {
      return 0;
    }
  BlueSharedLock(memory);
  uint32_t length = memory->guestScrapLength <= max ? memory->guestScrapLength : 0;

  memcpy(out, BlueGuestScrap(memory), length);
  pthread_mutex_unlock(&memory->lock);
  return length;
}

int BlueEmuSetScrap(const uint8_t *data, uint32_t length)
{
  if (!memory || !memory->scraps || length > BlueEmuScrapMax)
    {
      return 0;
    }
  BlueSharedLock(memory);
  memcpy(BlueHostScrap(memory), data, length);
  memory->hostScrapLength = length;
  pthread_mutex_unlock(&memory->lock);
  post(BlueScrapMessage);
  return 1;
}

uint32_t BlueEmuLink(char *out, uint32_t max)
{
  static uint32_t seen = 0;

  if (!memory || memory->linkSerial.load() == seen)
    {
      return 0;
    }
  BlueSharedLock(memory);
  seen = memory->linkSerial.load();
  uint32_t length = memory->linkLength < max ? memory->linkLength : max;

  memcpy(out, memory->link, length);
  pthread_mutex_unlock(&memory->lock);
  return length;
}

/* Asks the emulator for guest memory it cannot give Blue directly. */
static bool ask(uint32_t address, char *out, uint32_t length)
{
  BlueMessage message = { BluePeekMessage, (int32_t)address, (int32_t)length, 0 };
  std::lock_guard<std::mutex> lock(channel);
  char ok = 0;
  struct iovec into[2] = { { &ok, 1 }, { out, length } };
  struct msghdr reply = {};

  reply.msg_iov = into;
  reply.msg_iovlen = 2;
  return link_ >= 0
    && send(link_, &message, sizeof(message), MSG_NOSIGNAL) == sizeof(message)
    && recvmsg(link_, &reply, 0) == (ssize_t)length + 1 && ok;
}

/* Reads the emulator's memory in place.  1 when read, 0 when the address is
   not readable, -1 when the emulator has to be asked instead. */
static int direct(uint32_t address, void *out, uint32_t length)
{
#ifdef __linux__
  /* Cleared when the system does not let Blue read its child's memory. */
  static bool allowed = true;
  int ranges = memory->ranges.load();

  if (!allowed || ranges <= 0)
    {
      return -1;
    }
  for (int i = 0; i < ranges; i++)
    {
      uint32_t from = address - memory->range[i].address;

      if (address >= memory->range[i].address
          && (uint64_t)from + length <= memory->range[i].length)
        {
          struct iovec here = { out, length };
          struct iovec there
            = { (void *)(uintptr_t)(memory->range[i].host + from), length };

          if (process_vm_readv(child, &here, 1, &there, 1, 0)
              == (ssize_t)length)
            {
              return 1;
            }
          allowed = errno != EPERM && errno != ENOSYS;
          return allowed ? 0 : -1;
        }
    }
  return 0;
#else
  return -1;
#endif
}

int BlueEmuPeek(uint32_t address, void *out, uint32_t length)
{
  if (!memory || link_ < 0 || memory->serial.load() == 0)
    {
      return 0;
    }
  int read = direct(address, out, length);

  if (read >= 0)
    {
      return read;
    }
  for (uint32_t done = 0; done < length; )
    {
      uint32_t part = length - done < BluePeekMax ? length - done : BluePeekMax;

      if (!ask(address + done, (char *)out + done, part))
        {
          return 0;
        }
      done += part;
    }
  return 1;
}

#define BLUE_EMU_CRASHED
#include "BlueEmuAPI.cpp"
