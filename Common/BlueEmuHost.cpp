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
#include <signal.h>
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

/*
 * This definition is found before ALSA's by an emulator library that plays
 * through ALSA.  While muted it plays silence instead, at the same pace.
 */
extern "C" __attribute__((visibility("default")))
long snd_pcm_writei(void *pcm, const void *buffer, unsigned long frames)
{
  static auto write = (long (*)(void *, const void *, unsigned long))
    dlsym(RTLD_NEXT, "snd_pcm_writei");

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
          if (serial % 15 == 0)
            {
              publishApps();
            }
          memory->serial = serial;
        }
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
  char started = emu->Start(argv[1]) != 0;
  pthread_t thread;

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
