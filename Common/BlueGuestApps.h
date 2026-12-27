/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * What BlueGuestApps.cpp and the guest event hook of an emulator that uses it
 * ask of each other.  SheepRazor's and Basilisk II's do.
 */

#ifndef BLUE_GUEST_APPS_H
#define BLUE_GUEST_APPS_H

#include "cpu_emulation.h"
#include "macos_util.h"

struct M68kRegisters;

/* From the event hook, once the Finder runs. */
void BlueEmuAppsHook(const M68kRegisters *regs);
/* The guest has restarted. */
void BlueEmuAppsReset(void);

/* The hook's side: bringing to the front the program whose serial number is
   at psn, and sending it "quit", with three AEDescs' room to do it in. */
void BlueEmuSetFront(const M68kRegisters *regs, uint32 psn);
void BlueEmuSendQuit(const M68kRegisters *regs, uint32 psn, uint32 target,
                     uint32 event, uint32 reply);

#ifdef BLUE_BASILISK
/* SheepRazor's way of putting code in the guest, done by guest_blue.cpp. */
uint32 BlueProcedure(const uint8 *code, uint32 size);
struct SheepMem { static uint32 ReserveProc(uint32 size); };
#define BUILD_SHEEPSHAVER_PROCEDURE(PROC) \
  const uint32 PROC = BlueProcedure(PROC##_template, sizeof(PROC##_template))
#ifndef FOURCC
#define FOURCC(a, b, c, d) \
  (((uint32)(a) << 24) | ((uint32)(b) << 16) | ((uint32)(c) << 8) | (uint32)(d))
#endif
#else
#include "thunks.h"
#endif

#endif
