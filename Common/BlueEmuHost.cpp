/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The main program of a backend's emulator process.  It is linked with that
 * backend's emulator library, takes Blue's calls from the socket and keeps
 * what the guest shows in the shared memory (BlueEmuIPC.h).  Built into a
 * program with an emulator, the whole is under the emulator's license too.
 */

#include "BlueEmuIPC.h"

#include <dlfcn.h>
#include <inttypes.h>
#include <signal.h>
#include <time.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/uio.h>
#include <unistd.h>

#include <vector>

static const BlueEmuAPI *emu;
static BlueShared *memory;
static std::atomic<bool> paused, muted;

static int64_t seconds(void)
{
  struct timespec now;

  clock_gettime(CLOCK_MONOTONIC, &now);
  return now.tv_sec;
}

/* What the network code has moved; see the definitions of recv and send. */
static std::atomic<uint64_t> moved;

/*
 * Found before the C library's by an emulator library's network code, so that
 * a download counts as being busy.  The socket to Blue does not count.
 */
extern "C" __attribute__((visibility("default")))
ssize_t recv(int fd, void *buffer, size_t length, int flags)
{
  ssize_t n = recvfrom(fd, buffer, length, flags, nullptr, nullptr);

  if (n > 0 && fd != BlueSocketFD)
    {
      moved += n;
    }
  return n;
}

extern "C" __attribute__((visibility("default")))
ssize_t send(int fd, const void *buffer, size_t length, int flags)
{
  ssize_t n = sendto(fd, buffer, length, flags, nullptr, 0);

  if (n > 0 && fd != BlueSocketFD)
    {
      moved += n;
    }
  return n;
}

/* What has been read and written so far, from files and the network. */
static uint64_t traffic(void)
{
  uint64_t total = moved.load(), value;
  char name[32];
  FILE *io = fopen("/proc/self/io", "r");

  if (io)
    {
      while (fscanf(io, "%31s %" SCNu64, name, &value) == 2)
        {
          if (!strcmp(name, "rchar:") || !strcmp(name, "wchar:"))
            {
              total += value;
            }
        }
      fclose(io);
    }
  return total;
}

/* Every five seconds: more than 200 KB since is being busy. */
static void measure(void)
{
  static int64_t at;
  static uint64_t before;
  int64_t now = seconds();

  if (now - at < 5)
    {
      return;
    }
  uint64_t total = traffic();

  if (at != 0 && total - before > 200 * 1024)
    {
      memory->busyAt = now;
    }
  at = now;
  before = total;
}

/*
 * This definition is found before ALSA's by an emulator library that plays
 * through ALSA.  While muted it plays silence instead, at the same pace.
 */
extern "C" __attribute__((visibility("default")))
long snd_pcm_writei(void *pcm, const void *buffer, unsigned long frames)
{
  static auto write = (long (*)(void *, const void *, unsigned long))
    dlsym(RTLD_NEXT, "snd_pcm_writei");

  static auto sampleBytes = (long (*)(void *, long))
    dlsym(RTLD_NEXT, "snd_pcm_frames_to_bytes");

  /* Sound, not the silence some emulators keep writing. */
  if (memory && buffer && sampleBytes)
    {
      const char *p = static_cast<const char *>(buffer);
      long n = sampleBytes(pcm, frames);

      if (n > 1 && memcmp(p, p + 1, n - 1) != 0)
        {
          memory->busyAt = seconds();
        }
    }
  if (muted)
    {
      static auto size = (int (*)(void **))
        dlsym(RTLD_NEXT, "snd_pcm_hw_params_malloc");
      static auto current = (int (*)(void *, void *))
        dlsym(RTLD_NEXT, "snd_pcm_hw_params_current");
      static auto format = (int (*)(const void *, int *))
        dlsym(RTLD_NEXT, "snd_pcm_hw_params_get_format");
      static auto bytes = (long (*)(void *, long))
        dlsym(RTLD_NEXT, "snd_pcm_frames_to_bytes");
      static auto silence = (int (*)(int, void *, unsigned))
        dlsym(RTLD_NEXT, "snd_pcm_format_set_silence");
      static auto channels = (int (*)(const void *, unsigned *))
        dlsym(RTLD_NEXT, "snd_pcm_hw_params_get_channels");
      static void *params;
      static std::vector<char> quiet;
      int f;
      unsigned n;

      if ((params || size(&params) == 0) && current(pcm, params) == 0
          && format(params, &f) == 0 && channels(params, &n) == 0)
        {
          quiet.resize(bytes(pcm, frames));
          silence(f, quiet.data(), frames * n);
          return write(pcm, quiet.data(), frames);
        }
    }
  return write(pcm, buffer, frames);
}

static void memoryRanges(void)
{
  BlueEmuRange found[BlueRangeMax];
  int n = BlueEmuMemory ? BlueEmuMemory(found, BlueRangeMax) : 0;

  for (int i = 0; i < n; i++)
    {
      memory->range[i].address = found[i].address;
      memory->range[i].length = found[i].length;
      memory->range[i].host = (uintptr_t)found[i].host;
    }
  memory->ranges = n;
}

/* Copies a new frame into the shared memory.  The shared lock is taken first,
   so the emulator's own lock is never held while Blue is waited for. */
static void publish(void)
{
  BlueEmuWindow list[BlueWindowMax];
  uint64_t offset = 0;
  int width = 0, height = 0;

  BlueSharedLock(memory);
  emu->Lock();
  const uint32_t *screen = emu->Screen(&width, &height);

  if (screen && (size_t)width * height * 4 <= BlueScreenBytes)
    {
      memcpy(BlueScreenPixels(memory), screen, (size_t)width * height * 4);
      memory->width = width;
      memory->height = height;
      memory->density = emu->Density ? emu->Density() : 1;
    }
  int n = emu->Windows(list, BlueWindowMax), kept = 0;

  for (int i = 0; i < n; i++)
    {
      int w, h;
      uint32_t version;
      const uint32_t *pixels = emu->WindowPixels(list[i].address, &w, &h,
                                                 &version);
      size_t size = pixels ? (size_t)w * h * 4 : 0;

      if (!pixels || offset + size > BluePieceBytes)
        {
          continue;
        }
      /* Still in its place unless it or one before it changed. */
      bool same = kept < memory->windows
        && memory->list[kept].address == list[i].address
        && memory->piece[kept].offset == offset && memory->piece[kept].w == w
        && memory->piece[kept].h == h
        && memory->piece[kept].version == version;

      if (!same)
        {
          memcpy(BluePieces(memory) + offset, pixels, size);
        }
      memory->list[kept] = list[i];
      memory->piece[kept].offset = offset;
      memory->piece[kept].w = w;
      memory->piece[kept].h = h;
      memory->piece[kept].version = version;
      offset += size;
      kept++;
    }
  memory->windows = kept;
  emu->Unlock();
  pthread_mutex_unlock(&memory->lock);
}

static void publishApps(void)
{
  static BlueEmuApp list[BlueEmuAppMax];
  int n = emu->Apps ? emu->Apps(list, BlueEmuAppMax) : 0;

  BlueSharedLock(memory);
  memory->apps = n;
  memcpy(memory->app, list, n * sizeof(BlueEmuApp));
  pthread_mutex_unlock(&memory->lock);
}

static void publishCursor(void)
{
  static BlueEmuCursor now;

  if (emu->CursorImage && emu->CursorImage(&now)
      && now.serial != memory->cursor.serial)
    {
      BlueSharedLock(memory);
      memory->cursor = now;
      pthread_mutex_unlock(&memory->lock);
    }
}

static void *watch(void *)
{
  uint32_t shown = 0, copied = 0;

  for (;;)
    {
      uint32_t serial = emu->Serial();

      if (serial != shown)
        {
          shown = serial;
          if (memory->ranges.load() < 0)
            {
              memoryRanges();
            }
          publish();
          publishCursor();
          memory->serial = serial;
        }
      /* By the clock, not by frames: a screen at rest must not leave a
         program that has gone in the list. */
      static struct timespec told;
      struct timespec now;

      clock_gettime(CLOCK_MONOTONIC, &now);
      if ((now.tv_sec - told.tv_sec) * 1000
          + (now.tv_nsec - told.tv_nsec) / 1000000 >= 250)
        {
          told = now;
          publishApps();
        }
      if (emu->Heartbeat)
        {
          memory->heartbeat = emu->Heartbeat();
        }
      measure();
      uint32_t clip = emu->ClipboardSerial();

      if (clip != copied)
        {
          copied = clip;
          BlueSharedLock(memory);
          memory->guestClipLength = emu->Clipboard(memory->guestClip,
                                                   BlueClipMax);
          memory->guestScrapLength = emu->Scrap
            ? emu->Scrap(BlueGuestScrap(memory), BlueEmuScrapMax) : 0;
          pthread_mutex_unlock(&memory->lock);
          memory->guestClipSerial = clip;
        }
      if (emu->Link)
        {
          char link[BlueLinkMax];
          uint32_t length = emu->Link(link, sizeof(link));

          if (length)
            {
              BlueSharedLock(memory);
              memcpy(memory->link, link, length);
              memory->linkLength = length;
              pthread_mutex_unlock(&memory->lock);
              memory->linkSerial++;
            }
        }
      if (!emu->Running())
        {
          /* The guest has shut down, and Blue learns it from the socket. */
          memory->shutDown = 1;
          fflush(nullptr);
          _exit(0);
        }
      usleep(paused ? 50000 : 2000);
    }
  return nullptr;
}

static void answer(uint32_t address, uint32_t length)
{
  static std::vector<char> bytes(BluePeekMax);
  char ok = length <= BluePeekMax && emu->Peek(address, bytes.data(), length);
  struct iovec from[2] = { { &ok, 1 }, { bytes.data(), length } };
  struct msghdr reply = {};

  reply.msg_iov = from;
  reply.msg_iovlen = 2;
  (void)sendmsg(BlueSocketFD, &reply, MSG_NOSIGNAL);
}

int main(int argc, char **argv)
{
  void *map = mmap(nullptr, BlueSharedSize, PROT_READ | PROT_WRITE,
                   MAP_SHARED, BlueMemoryFD, 0);

  if (argc != 2 || map == MAP_FAILED)
    {
      fprintf(stderr, "This program is run by Blue.\n");
      return 1;
    }
  close(BlueMemoryFD);
  memory = static_cast<BlueShared *>(map);
  emu = BlueEmuGetAPI();

  memory->scraps = emu->Scrap && emu->SetScrap;
  setvbuf(stdout, nullptr, _IOLBF, 0);
  char started = emu->Start(argv[1]) != 0;
  pthread_t thread;

  /* The end of a session signals every program in it: Blue then shuts the
     guest down in its own time, and this ends when Blue has gone. */
  signal(SIGTERM, SIG_IGN);
  signal(SIGHUP, SIG_IGN);
  signal(SIGINT, SIG_IGN);

  if (started && pthread_create(&thread, nullptr, watch, nullptr) != 0)
    {
      started = 0;
    }
  if (send(BlueSocketFD, &started, 1, MSG_NOSIGNAL) != 1 || !started)
    {
      _exit(1);
    }
  for (;;)
    {
      struct
      {
        BlueMessage head;
        char data[BluePathMax];
      } message;
      ssize_t n = recv(BlueSocketFD, &message, sizeof(message), 0);

      if (n < (ssize_t)sizeof(message.head))
        {
          /* Blue has gone. */
          fflush(nullptr);
          _exit(0);
        }
      int a = message.head.a, b = message.head.b;

      switch (message.head.type)
        {
        case BlueMouseMoveMessage:
          emu->MouseMove(a, b);
          break;
        case BlueMouseButtonMessage:
          emu->MouseButton(a);
          break;
        case BlueKeyMessage:
          emu->Key(a, b);
          break;
        case BlueSelectWindowMessage:
          emu->SelectWindow(a, b);
          break;
        case BlueOpenMessage:
          message.data[sizeof(message.data) - 1] = 0;
          emu->Open(message.data);
          break;
        case BlueOpenInMessage:
          message.data[sizeof(message.data) - 1] = 0;
          if (emu->OpenIn)
            {
              emu->OpenIn((uint64_t)(uint32_t)a << 32 | (uint32_t)b,
                          message.data);
            }
          else
            {
              emu->Open(message.data);
            }
          break;
        case BlueClipboardMessage:
          {
            std::vector<char> text;

            BlueSharedLock(memory);
            text.assign(memory->hostClip,
                        memory->hostClip + memory->hostClipLength);
            pthread_mutex_unlock(&memory->lock);
            emu->SetClipboard(text.data(), text.size());
          }
          break;
        case BlueScrapMessage:
          {
            std::vector<uint8_t> scrap;

            BlueSharedLock(memory);
            scrap.assign(BlueHostScrap(memory),
                         BlueHostScrap(memory) + memory->hostScrapLength);
            pthread_mutex_unlock(&memory->lock);
            if (emu->SetScrap)
              {
                emu->SetScrap(scrap.data(), scrap.size());
              }
          }
          break;
        case BluePausedMessage:
          paused = a != 0;
          emu->SetPaused(a);
          break;
        case BlueMutedMessage:
          muted = a != 0;
          break;
        case BlueFrontAppMessage:
        case BlueQuitAppMessage:
          {
            uint64_t id = (uint64_t)(uint32_t)a << 32 | (uint32_t)b;
            auto call = message.head.type == BlueFrontAppMessage
              ? emu->FrontApp : emu->QuitApp;

            if (call)
              {
                call(id);
              }
          }
          break;
        case BluePeekMessage:
          answer(a, b);
          break;
        }
    }
}
