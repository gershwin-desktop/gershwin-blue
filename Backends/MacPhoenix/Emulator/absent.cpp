/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/* What MacPhoenix's core names of parts Blue does not build: the PowerPC
   machine, its web server and its serial ports. */

#include <stdint.h>
#include <stdlib.h>

#include <string>

#include "platform.h"

namespace ppc
{
uint32_t RAMBase, RAMSize, ROMBase, KernelDataAddr;
uint8_t *RAMBaseHost, *ROMBaseHost;
}

uint32_t PVR, TimebaseSpeed;
uintptr_t VMBaseDiff;

namespace storage
{
std::string json_escape(const std::string &s)
{
  return s;
}
}

extern "C" void cpu_ppc_mame_install(Platform *) {}
extern "C" bool kpx_sheep_mem_init(void) { return false; }
extern "C" void kpx_set_signal_stack(uintptr_t) {}

bool InitAll_PPC(const char *)
{
  return false;
}

bool DecodeROM(unsigned char *, unsigned int)
{
  return false;
}

/* The alert sound, which needs MacPhoenix's own sound output. */
void SoundMgr_SysBeep(uint16_t)
{
}

void serial_unix_init(void)
{
}

void serial_unix_exit(void)
{
}
