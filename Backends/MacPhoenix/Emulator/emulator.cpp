/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * MacPhoenix's ROM machine as a library for Blue: its thread, settings, input
 * and guest memory.  The screen, windows, sound, clipboard and what is done
 * inside the guest are Blue's Basilisk II drivers, which MacPhoenix's core,
 * descended from it, takes as they are.
 */

#include "sysdeps.h"

#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>

#include <map>
#include <string>
#include <vector>

#include "adb.h"
#include "cpu_context.h"
#include "cpu_emulation.h"
#include "cpu_m68k.h"
#include "emulator_config.h"
#include "main.h"
#include "platform.h"
#include "sigsegv.h"
#include "timer_interrupt.h"
#include "user_strings.h"
#include "xpram.h"

#include "blue.h"
#include "prefs.h"

/* What MacPhoenix's own main program defines. */
bool CPUIs68060;
bool TwentyFourBitAddressing;

void ErrorAlert(const char *text)
{
  fprintf(stderr, "ERROR: %s\n", text);
}

void WarningAlert(const char *text)
{
  fprintf(stderr, "WARNING: %s\n", text);
}

void DisableInterrupt(void) {}
void EnableInterrupt(void) {}

namespace
{
std::multimap<std::string, std::string> settings;
std::string folder;
volatile int running;
volatile bool crashed;
/* Held while guest memory is read from outside, and to take it away. */
pthread_mutex_t memory = PTHREAD_MUTEX_INITIALIZER;
bool gone;
CPUContext context;

/* Only the guest's RAM and ROM are the program's to misuse. */
sigsegv_return_t fault(sigsegv_info_t *info)
{
#if HAVE_SIGSEGV_SKIP_INSTRUCTION
  uint8 *at = (uint8 *)sigsegv_get_fault_address(info);

  if (ROMBaseHost && at >= ROMBaseHost && at < ROMBaseHost + ROMSize)
    {
      return SIGSEGV_RETURN_SKIP_INSTRUCTION;
    }
#endif
  return SIGSEGV_RETURN_FAILURE;
}

/* The settings Blue wrote, a name and a value a line. */
bool readSettings(const std::string &path)
{
  FILE *f = fopen(path.c_str(), "r");
  char line[4096];

  if (!f)
    {
      return false;
    }
  while (fgets(line, sizeof(line), f))
    {
      line[strcspn(line, "\n")] = 0;
      char *value = strchr(line, ' ');

      if (value)
        {
          *value++ = 0;
          settings.insert({ line, value });
        }
    }
  fclose(f);
  return true;
}

void *emulator(void *)
{
  config::EmulatorConfig &cfg = config::EmulatorConfig::instance();

  cfg.backend = config::Backend::UAE;
  cfg.rom_path = PrefsFindString("rom") ? PrefsFindString("rom") : "";
  cfg.ram_mb = PrefsFindInt32("ramsize") >> 20;
  for (int i = 0; PrefsFindString("disk", i); i++)
    {
      cfg.disk_paths.push_back(PrefsFindString("disk", i));
    }
  if (PrefsFindString("extfs"))
    {
      cfg.extfs_paths.push_back(PrefsFindString("extfs"));
    }
  cfg.model_id = PrefsFindInt32("modelid");
  cfg.idlewait = true;

  static uint8_t stack[0x10000];
  stack_t signals = {};

  signals.ss_sp = stack;
  signals.ss_size = sizeof(stack);
  sigaltstack(&signals, nullptr);
  sigsegv_install_handler(fault);

  platform_init();
  cpu_m68k_install(&g_platform, "uae", false);
  if (!context.init_m68k(cfg))
    {
      crashed = true;
      running = 0;
      return nullptr;
    }
  g_platform.cpu_execute_fast();
  running = 0;
  return nullptr;
}

void end(bool failed)
{
  BlueEmuExiting();
  stop_timer_interrupt();
  ExitAll();
  crashed = failed;
  BlueEmuExited(failed);
}
}

const char *PrefsFindString(const char *name, int index)
{
  auto range = settings.equal_range(name);

  for (auto i = range.first; i != range.second; ++i)
    {
      if (index-- == 0)
        {
          return i->second.c_str();
        }
    }
  return nullptr;
}

bool PrefsFindBool(const char *name)
{
  const char *value = PrefsFindString(name);

  return value && strcmp(value, "true") == 0;
}

int PrefsFindInt32(const char *name)
{
  const char *value = PrefsFindString(name);

  return value ? atoi(value) : 0;
}

/* The clock's and startup disk's settings, kept in the folder. */
void LoadXPRAM(const char *)
{
  FILE *f = fopen((folder + "/xpram").c_str(), "rb");

  if (f)
    {
      (void)!fread(XPRAM, 1, XPRAM_SIZE, f);
      fclose(f);
    }
}

void SaveXPRAM(void)
{
  FILE *f = fopen((folder + "/xpram").c_str(), "wb");

  if (f)
    {
      fwrite(XPRAM, 1, XPRAM_SIZE, f);
      fclose(f);
    }
}

/* The guest shut down. */
void ShutdownEmulator(void)
{
  end(false);
}

void QuitEmulator(void)
{
  end(true);
}

void BlueEmuExiting(void)
{
  pthread_mutex_lock(&memory);
  gone = true;
  pthread_mutex_unlock(&memory);
}

void BlueEmuExited(int)
{
  running = 0;
  pthread_exit(nullptr);
}

int BlueEmuStart(const char *vmdir)
{
  static bool started;
  pthread_t thread;
  pthread_attr_t attr;

  /* The emulator's globals allow one run per process. */
  if (started)
    {
      return running;
    }
  started = true;
  folder = vmdir;
  if (!readSettings(folder + "/prefs"))
    {
      return 0;
    }
  running = 1;
  pthread_attr_init(&attr);
  pthread_attr_setstacksize(&attr, 16 * 1024 * 1024);
  if (pthread_create(&thread, &attr, emulator, nullptr) != 0)
    {
      running = 0;
    }
  else
    {
      pthread_detach(thread);
    }
  pthread_attr_destroy(&attr);
  return running;
}

int BlueEmuRunning(void)
{
  return running;
}

int BlueEmuCrashed(void)
{
  return crashed;
}

/* The ADB routines are safe once the emulator has set them up, which it has
   when it has published a frame. */
static bool ready(void)
{
  return running && !gone && BlueEmuSerial() != 0;
}

void BlueEmuMouseMove(int x, int y)
{
  if (ready())
    {
      ADBMouseMoved(x, y);
    }
}

void BlueEmuMouseButton(int down)
{
  if (!ready())
    {
      return;
    }
  if (down)
    {
      ADBMouseDown(0);
    }
  else
    {
      ADBMouseUp(0);
    }
}

void BlueEmuKey(int code, int down)
{
  if (!ready())
    {
      return;
    }
  if (down)
    {
      ADBKeyDown(code);
    }
  else
    {
      ADBKeyUp(code);
    }
}

/* RAM starts at 0, with the low memory globals in it. */
bool BlueGuestRead(uint32_t address, void *out, uint32_t length)
{
  if ((uint64)address + length > RAMSize)
    {
      return false;
    }
  Mac2Host_memcpy(out, address, length);
  return true;
}

int BlueEmuMemory(BlueEmuRange *out, int max)
{
  if (max < 1)
    {
      return 0;
    }
  out[0].address = 0;
  out[0].length = RAMSize;
  out[0].host = Mac2HostAddr(0);
  return 1;
}

int BlueEmuPeek(uint32_t address, void *out, uint32_t length)
{
  bool ok = false;

  pthread_mutex_lock(&memory);
  if (!gone && ready())
    {
      ok = BlueGuestRead(address, out, length);
    }
  pthread_mutex_unlock(&memory);
  return ok;
}
