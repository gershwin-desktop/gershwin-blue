/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * The calls of BlueEmu.h for MacPhoenix's Executor, built with it into a
 * library that runs in a process of its own (blue-emulator).  The settings
 * come from the file "settings" in the folder given to BlueEmuStart().
 */

#include "shared.h"
#include "hfs_sideload.h"
#include <sys/stat.h>
#include <unistd.h>

#include "executor_host.h"
#include "phoenix.h"

#include <base/common.h>
#include <vdriver/vdriver.h>
#include <syn68k_public.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstring>
#include <deque>
#include <filesystem>
#include <fstream>
#include <functional>
#include <map>
#include <thread>

using namespace Executor;

namespace Executor { void ROMlib_process_quit_all(int32_t refcon); }

namespace
{

/* Not a key: Blue asks the running programs to quit with it. */
const int BlueQuitKey = 0x100;

std::mutex frameLock;
std::vector<uint32_t> screen;           /* density pixels for each of the Mac's */
int screenWidth, screenHeight;
std::atomic<uint32_t> serial;
std::atomic<int> running, density{1};
bool appleSystem;       /* running Apple's System and Finder */

std::mutex layoutLock;
Layout layout;
std::vector<BlueEmuApp> apps;
bool layoutChanged;

struct Picture
{
  int w = 0, h = 0;
  uint32_t version = 0;
  std::vector<uint32_t> pixels;
};
struct Window
{
  BlueEmuWindow info;
  Picture picture;
};
std::vector<Window> windows;            /* held by frameLock */
uint32_t versions;

/* What the guest's thread is to do at its next event call. */
std::mutex todoLock;
std::condition_variable resumed;
std::deque<std::function<void()>> todo;
bool paused;

std::mutex clipLock;
std::string guestClip, hostClip;
uint32_t guestSerial, hostSerial, hostAtPut;

std::mutex cursorLock;
BlueEmuCursor cursor;

std::atomic<uint32_t> beats;

void later(std::function<void()> f)
{
  std::lock_guard<std::mutex> lock(todoLock);

  todo.push_back(std::move(f));
}

/*
 * Draws each window's picture from the screen, keeping what another window
 * covers as last seen.  "frameLock" is held.
 */
bool composeWindows(int d)
{
  Layout now;

  {
    std::lock_guard<std::mutex> lock(layoutLock);
    now = layout;
  }
  if (now.width * d != screenWidth || now.height * d != screenHeight)
    {
      return false;
    }

  /* Which window shows at each of the Mac's pixels. */
  std::vector<uint8_t> owner((size_t)now.width * now.height, 0xFF);
  auto paint = [&](const Box &b, uint8_t who) {
    int left = std::max(b.left, 0), right = std::min(b.right, now.width);

    for (int y = std::max(b.top, 0);
         y < std::min(b.bottom, now.height) && left < right; y++)
      {
        memset(&owner[(size_t)y * now.width + left], who, right - left);
      }
  };
  for (size_t i = now.windows.size(); i-- > 0;)
    {
      for (const Box &b : now.windows[i].shape)
        {
          paint(b, i);
        }
    }
  for (const Box &b : now.hidden)
    {
      paint(b, 0xFF);
    }

  std::map<uint32_t, Picture> old;
  for (Window &w : windows)
    {
      old[w.info.address] = std::move(w.picture);
    }

  bool changed = windows.size() != now.windows.size();
  std::vector<Window> next;

  for (size_t i = 0; i < now.windows.size(); i++)
    {
      const Seen &seen = now.windows[i];
      const BlueEmuWindow &info = seen.info;
      Picture picture = std::move(old[info.address]);
      int w = info.w * d, h = info.h * d;
      bool redrawn = picture.w != w || picture.h != h;

      if (redrawn)
        {
          /* Resized: what was there stays, from the top left. */
          std::vector<uint32_t> fresh((size_t)w * h, 0);

          for (const Box &b : seen.shape)
            {
              for (int y = (b.top - info.y) * d; y < (b.bottom - info.y) * d; y++)
                {
                  std::fill_n(&fresh[(size_t)y * w + (b.left - info.x) * d],
                              (b.right - b.left) * d, 0xFFFFFFFF);
                }
            }
          for (int y = 0; y < std::min(picture.h, h); y++)
            {
              for (int x = 0; x < std::min(picture.w, w); x++)
                {
                  if (fresh[(size_t)y * w + x]
                      && picture.pixels[(size_t)y * picture.w + x])
                    {
                      fresh[(size_t)y * w + x]
                        = picture.pixels[(size_t)y * picture.w + x];
                    }
                }
            }
          picture.pixels = std::move(fresh);
          picture.w = w;
          picture.h = h;
        }
      for (const Box &b : seen.shape)
        {
          int left = std::max(b.left, 0), right = std::min(b.right, now.width);

          for (int y = std::max(b.top, 0); y < std::min(b.bottom, now.height); y++)
            {
              for (int x = left; x < right; x++)
                {
                  if (owner[(size_t)y * now.width + x] != i)
                    {
                      continue;
                    }
                  for (int j = 0; j < d; j++)
                    {
                      const uint32_t *from
                        = &screen[(size_t)(y * d + j) * screenWidth + x * d];
                      uint32_t *to = &picture.pixels[(size_t)((y - info.y) * d + j) * w
                                                     + (x - info.x) * d];

                      for (int k = 0; k < d; k++)
                        {
                          if (to[k] != (from[k] | 0xFF000000))
                            {
                              to[k] = from[k] | 0xFF000000;
                              redrawn = true;
                            }
                        }
                    }
                }
            }
        }
      if (redrawn)
        {
          /* Never one used before: a new window can get an old one's
             address, and Blue must not take it for unchanged. */
          picture.version = ++versions;
          changed = true;
        }
      changed = changed || i >= windows.size()
        || memcmp(&windows[i].info, &info, sizeof(info)) != 0;
      next.push_back({ info, std::move(picture) });
    }
  windows = std::move(next);
  return changed;
}

/* A frame from the video thread, "d" pixels for each of the Mac's. */
void frame(const uint32_t *pixels, int width, int height, int d)
{
  std::lock_guard<std::mutex> lock(frameLock);
  size_t size = (size_t)width * height;
  bool changed = screen.size() != size || width != screenWidth
    || memcmp(screen.data(), pixels, size * 4) != 0;

  if (changed)
    {
      screen.assign(pixels, pixels + size);
      screenWidth = width;
      screenHeight = height;
      density = d;
    }
  {
    std::lock_guard<std::mutex> l(layoutLock);
    changed = changed || layoutChanged;
    layoutChanged = false;
  }
  if (changed)
    {
      composeWindows(d);
      serial++;
    }
}

/* At each event call of the guest's programs. */
void eventCall()
{
  static std::chrono::steady_clock::time_point next;

  beats++;
  for (;;)
    {
      std::function<void()> f;

      {
        std::unique_lock<std::mutex> lock(todoLock);

        resumed.wait(lock, [] { return !paused; });
        if (todo.empty())
          {
            break;
          }
        f = std::move(todo.front());
        todo.pop_front();
      }
      f();
    }
  auto now = std::chrono::steady_clock::now();

  if (now < next)
    {
      return;
    }
  next = now + std::chrono::milliseconds(30);

  Layout fresh = BlueReadLayout();
  std::vector<BlueEmuApp> running_ = BlueReadApps();
  std::lock_guard<std::mutex> lock(layoutLock);
  bool same = fresh.width == layout.width && fresh.height == layout.height
    && fresh.windows.size() == layout.windows.size()
    && fresh.hidden.size() == layout.hidden.size();

  for (size_t i = 0; same && i < fresh.windows.size(); i++)
    {
      same = memcmp(&fresh.windows[i].info, &layout.windows[i].info,
                    sizeof(BlueEmuWindow)) == 0
        && fresh.windows[i].shape.size() == layout.windows[i].shape.size();
    }
  layoutChanged = layoutChanged || !same;
  layout = std::move(fresh);
  apps = std::move(running_);
}

/* Executor does not run Apple's Open Transport, and the step it adds to
   Shut Down never returns: take its extensions out of the copied System. */
void removeNetworking(const std::string &extensions)
{
  std::error_code error;
  std::vector<std::filesystem::path> found;

  for (const auto &entry :
         std::filesystem::directory_iterator(extensions, error))
    {
      std::string name = entry.path().filename().string();

      for (const char *part : { "Open Transport", "Open Tpt", "OpenTpt",
                                "OpenTransport" })
        {
          if (name.find(part) != std::string::npos)
            {
              found.push_back(entry.path());
              break;
            }
        }
    }
  for (const auto &path : found)
    {
      std::filesystem::remove(path, error);
    }
}

std::map<std::string, std::string> settings(const std::string &folder)
{
  std::map<std::string, std::string> out;
  std::ifstream file(folder + "/settings");
  std::string line;

  while (std::getline(file, line))
    {
      size_t space = line.find(' ');

      if (space != std::string::npos)
        {
          out[line.substr(0, space)] += out.count(line.substr(0, space))
            ? "\n" + line.substr(space + 1) : line.substr(space + 1);
        }
    }
  return out;
}

}

int BlueEmuStart(const char *vmdir)
{
  if (running.exchange(1))
    {
      return 1;
    }

  std::map<std::string, std::string> set = settings(vmdir);
  executor_host::Config config;

  config.width = std::max(512, atoi(set["width"].c_str()));
  config.height = std::max(342, atoi(set["height"].c_str()));
  config.bpp = 32;
  config.ram_mb = std::max(32, atoi(set["ram"].c_str()));
  config.data_dir = std::string(vmdir) + "/mac";
  config.unimplemented_log = std::string(vmdir) + "/unimplemented.log";
  if (!set["shared"].empty())
    {
      std::string path = set["shared"];

      config.shared_folders = { path };
      config.shared_name = path.substr(path.rfind('/') + 1).substr(0, 27);
    }
  for (size_t from = 0; from < set["disk"].size();)
    {
      size_t to = std::min(set["disk"].find('\n', from), set["disk"].size());

      config.disks.push_back(set["disk"].substr(from, to - from));
      from = to + 1;
    }
  config.writable_images = true;
  if (!set["system"].empty())
    {
      /* Apple's System Folder, copied out of the disk into the volume the
         first time; what the user changes there stays. */
      std::string data = std::string(vmdir) + "/System 7.5.5";
      std::string folder = data + "/System Folder", error;
      bool finder = false;

      mkdir(data.c_str(), 0777);
      if (access((folder + "/System").c_str(), F_OK) != 0
          && !executor_host::sideload_system(set["system"], data, &finder,
                                             &error))
        {
          fprintf(stderr, "No System Folder from %s: %s\n",
                  set["system"].c_str(), error.c_str());
          return 0;
        }
      removeNetworking(folder + "/Extensions");
      if (access((folder + "/Finder").c_str(), F_OK) != 0)
        {
          fprintf(stderr, "No Finder in %s\n", folder.c_str());
          return 0;
        }
      appleSystem = true;
      config.data_dir = data;
      config.app = folder + "/Finder";
    }
  config.prefer_ppc = set["ppc"] == "1";
  config.scale = std::max(1, atoi(set["scale"].c_str()));
  config.on_frame = [](const uint32_t *p, int w, int h) { frame(p, w, h, 1); };
  config.on_frame_scaled = [](const uint32_t *p, int sw, int sh,
                              const uint32_t *, int w, int) {
    frame(p, sw, sh, sw / w);
  };
  config.on_cursor = [](const uint8_t data[32], const uint8_t mask[32],
                        int hotX, int hotY, bool visible) {
    std::lock_guard<std::mutex> lock(cursorLock);

    cursor.serial++;
    cursor.w = cursor.h = visible ? 16 : 0;
    cursor.hotX = hotX;
    cursor.hotY = hotY;
    for (int i = 0; i < 256; i++)
      {
        int bit = 0x80 >> (i & 7);

        cursor.argb[i] = !(mask[i / 8] & bit) ? 0
          : (data[i / 8] & bit) ? 0xFF000000 : 0xFFFFFFFF;
      }
  };
  config.on_audio = BluePlay;

  PhoenixVideoDriver::putScrapHook = [](const char *text, size_t length) {
    std::lock_guard<std::mutex> lock(clipLock);

    guestClip.assign(text, length);
    hostAtPut = hostSerial;
    guestSerial++;
  };
  PhoenixVideoDriver::getScrapHook = [](std::string &text) {
    std::lock_guard<std::mutex> lock(clipLock);

    text = hostClip;
    return hostSerial != hostAtPut;
  };
  executor_host::set_event_poll_hook(eventCall);

  std::thread([config] {
    int status = executor_host::run(config);

    fprintf(stderr, "Executor ended (%d)\n", status);
    running = 0;
  }).detach();
  return 1;
}

int BlueEmuRunning(void)
{
  return running;
}

int BlueEmuCrashed(void)
{
  return 0;
}

uint32_t BlueEmuSerial(void)
{
  return serial;
}

void BlueEmuLock(void)
{
  frameLock.lock();
}

void BlueEmuUnlock(void)
{
  frameLock.unlock();
}

const uint32_t *BlueEmuScreen(int *width, int *height)
{
  if (screen.empty())
    {
      return nullptr;
    }
  *width = screenWidth;
  *height = screenHeight;
  return screen.data();
}

int BlueEmuDensity(void)
{
  return density;
}

int BlueEmuWindows(BlueEmuWindow *out, int max)
{
  int n = std::min<int>(windows.size(), max);

  for (int i = 0; i < n; i++)
    {
      out[i] = windows[i].info;
    }
  return n;
}

const uint32_t *BlueEmuWindowPixels(uint32_t address, int *w, int *h,
                                    uint32_t *version)
{
  for (const Window &window : windows)
    {
      if (window.info.address == address && window.picture.w > 0)
        {
          *w = window.picture.w;
          *h = window.picture.h;
          *version = window.picture.version;
          return window.picture.pixels.data();
        }
    }
  return nullptr;
}

void BlueEmuMouseMove(int x, int y)
{
  executor_host::mouse_moved(x, y);
}

void BlueEmuMouseButton(int down)
{
  executor_host::mouse_button(down != 0);
}

/* Blue's key codes are the Mac's virtual ones, which the drivers of
   Executor's front ends pass on as they are. */
void BlueEmuKey(int macKeyCode, int down)
{
  IEventListener *sink = EventSink::instance.get();

  if (!sink || !running)
    {
      return;
    }
  if (macKeyCode == BlueQuitKey)
    {
      if (down)
        {
          if (appleSystem)
            {
              /* The Finder takes no Command-Q: what its Shut Down asks of
                 the Process Manager. */
              later([] { ::Executor::ROMlib_process_quit_all(0); });
            }
          else
            {
              sink->requestQuit();
            }
        }
      return;
    }
  sink->keyboardEvent(down != 0, macKeyCode & 0x7F);
}

void BlueEmuSelectWindow(uint32_t address, uint32_t)
{
  later([address] { BlueSelect(address); });
}

void BlueEmuOpen(const char *macPath)
{
  std::string path = macPath;

  later([path] { BlueOpenFile(path, 0); });
}

void BlueEmuOpenIn(uint64_t id, const char *macPath)
{
  std::string path = macPath;

  later([path, id] { BlueOpenFile(path, (uint32_t)id); });
}

uint32_t BlueEmuClipboardSerial(void)
{
  std::lock_guard<std::mutex> lock(clipLock);

  return guestSerial;
}

uint32_t BlueEmuClipboard(char *out, uint32_t max)
{
  std::lock_guard<std::mutex> lock(clipLock);
  uint32_t length = std::min<size_t>(guestClip.size(), max);

  memcpy(out, guestClip.data(), length);
  return length;
}

void BlueEmuSetClipboard(const char *text, uint32_t length)
{
  {
    std::lock_guard<std::mutex> lock(clipLock);

    hostClip.assign(text, length);
    hostSerial++;
  }
  /* Programs with a scrap of their own read ours when they are resumed. */
  if (IEventListener *sink = EventSink::instance.get())
    {
      sink->resumeEvent(true);
    }
}

/* The guest stops at its next event call. */
void BlueEmuSetPaused(int to)
{
  {
    std::lock_guard<std::mutex> lock(todoLock);

    paused = to != 0;
  }
  resumed.notify_all();
}

/* Where guest memory is: each quarter of its addresses has its own place. */
int BlueEmuMemory(BlueEmuRange *out, int max)
{
  int n = 0;

  for (int i = 0; i < 4 && n < max; i++)
    {
      if (ROMlib_sizes[i])
        {
          uint32_t address = (uint32_t)i << 30;

          out[n].address = address;
          out[n].length = std::min<uint64_t>(ROMlib_sizes[i], 0x40000000);
          out[n].host = (const void *)(uintptr_t)(address + ROMlib_offsets[i]);
          n++;
        }
    }
  return n;
}

int BlueEmuPeek(uint32_t address, void *out, uint32_t length)
{
  int i = address >> 30;
  uint64_t at = address - ((uint32_t)i << 30);

  if (!running || at + length > ROMlib_sizes[i])
    {
      return 0;
    }
  memcpy(out, (const void *)(uintptr_t)(address + ROMlib_offsets[i]), length);
  return 1;
}

int BlueEmuApps(BlueEmuApp *out, int max)
{
  std::lock_guard<std::mutex> lock(layoutLock);
  int n = std::min<int>(apps.size(), max);

  std::copy_n(apps.begin(), n, out);
  return n;
}

void BlueEmuFrontApp(uint64_t id)
{
  later([id] { BlueFront((uint32_t)id); });
}

void BlueEmuQuitApp(uint64_t id)
{
  later([id] { BlueQuitProgram((uint32_t)id); });
}

int BlueEmuCursorImage(BlueEmuCursor *out)
{
  std::lock_guard<std::mutex> lock(cursorLock);

  *out = cursor;
  return cursor.serial != 0;
}

uint32_t BlueEmuHeartbeat(void)
{
  return beats;
}
