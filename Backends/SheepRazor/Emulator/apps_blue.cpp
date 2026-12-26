/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * Which programs run in the guest, with their icons, for Blue to show in the
 * Dock.  Once a second, from the guest's event loop (open_blue.cpp), the
 * Process Manager is asked for the programs and the Desktop Manager for the
 * icon of each new one.
 */

#include "sysdeps.h"

#include <pthread.h>
#include <string.h>
#include <deque>
#include <map>
#include <vector>

#include "cpu_emulation.h"
#include "emul_op.h"
#include "macos_util.h"
#include "main.h"
#include "thunks.h"

#include "BlueEmu.h"

/* In open_blue.cpp. */
extern void BlueEmuSetFront(const M68kRegisters *regs, uint32 psn);
extern void BlueEmuSendQuit(const M68kRegisters *regs, uint32 psn, uint32 target,
							uint32 event, uint32 reply);

static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static std::vector<BlueEmuApp> running;
static std::deque<uint64_t> to_front, to_quit;

/* Offsets into the scratch area in guest memory. */
enum {
	PSN = 0,
	INFO = 8,		// ProcessInfoRec, 60 bytes
	NAME = 68,		// Str32
	SPEC = 102,		// FSSpec, 70 bytes
	PB = 172,		// DTPBRec, 104 bytes
	ICON = 280,		// an icon, 1024 bytes
	TARGET = 1304,	// AEDescs, 8 bytes each
	EVENT = 1312,
	REPLY = 1320,
	SIZE = 1328
};
static uint32 scratch = 0;

void BlueEmuFrontApp(uint64_t app)
{
	pthread_mutex_lock(&mutex);
	to_front.push_back(app);
	pthread_mutex_unlock(&mutex);
}

void BlueEmuQuitApp(uint64_t app)
{
	pthread_mutex_lock(&mutex);
	to_quit.push_back(app);
	pthread_mutex_unlock(&mutex);
}

int BlueEmuApps(BlueEmuApp *out, int max)
{
	pthread_mutex_lock(&mutex);
	const int n = (int)running.size() < max ? (int)running.size() : max;
	if (n > 0)
		memcpy(out, &running[0], n * sizeof(BlueEmuApp));
	pthread_mutex_unlock(&mutex);
	return n;
}

static bool next_process(const M68kRegisters *regs)
{
	static const uint8 next_template[] = {
		0x55, 0x8f,					// subq.l	#2,sp
		0x2f, 0x0a,					// move.l	a2,-(sp)		serial number
		0x3f, 0x3c, 0x00, 0x38,		// move.w	#$38,-(sp)		GetNextProcess
		0xa8, 0x8f,					// _OSDispatch
		0x30, 0x1f,					// move.w	(sp)+,d0
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	BUILD_SHEEPSHAVER_PROCEDURE(next);
	M68kRegisters r = *regs;
	r.a[2] = scratch + PSN;
	Execute68k(next, &r);
	return (int16)r.d[0] == 0;
}

static bool process_information(const M68kRegisters *regs)
{
	static const uint8 information_template[] = {
		0x55, 0x8f,					// subq.l	#2,sp
		0x2f, 0x0a,					// move.l	a2,-(sp)		serial number
		0x2f, 0x0b,					// move.l	a3,-(sp)		information
		0x3f, 0x3c, 0x00, 0x3a,		// move.w	#$3a,-(sp)		GetProcessInformation
		0xa8, 0x8f,					// _OSDispatch
		0x30, 0x1f,					// move.w	(sp)+,d0
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	BUILD_SHEEPSHAVER_PROCEDURE(information);
	Mac_memset(scratch + INFO, 0, 60);
	WriteMacInt32(scratch + INFO, 60);					// processInfoLength
	WriteMacInt32(scratch + INFO + 4, scratch + NAME);	// processName
	WriteMacInt32(scratch + INFO + 56, scratch + SPEC);	// processAppSpec
	M68kRegisters r = *regs;
	r.a[2] = scratch + PSN;
	r.a[3] = scratch + INFO;
	Execute68k(information, &r);
	return (int16)r.d[0] == 0;
}

/* One call of the Desktop Manager on the parameter block. */
static bool desktop_manager(const M68kRegisters *regs, int selector)
{
	static const uint8 path_template[] = {
		0x20, 0x4a,					// movea.l	a2,a0
		0x70, 0x20,					// moveq	#$20,d0			PBDTGetPath
		0xa2, 0x60,					// _HFSDispatch
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	static const uint8 icon_template[] = {
		0x20, 0x4a,					// movea.l	a2,a0
		0x70, 0x23,					// moveq	#$23,d0			PBDTGetIcon
		0xa2, 0x60,					// _HFSDispatch
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	BUILD_SHEEPSHAVER_PROCEDURE(path);
	BUILD_SHEEPSHAVER_PROCEDURE(icon);
	M68kRegisters r = *regs;
	r.a[2] = scratch + PB;
	Execute68k(selector == 0x20 ? path : icon, &r);
	return (int16)ReadMacInt16(scratch + PB + 16) == 0;	// ioResult
}

/* One of the program's icons from the desktop database, into the scratch area. */
static bool get_icon(const M68kRegisters *regs, int16 database, uint8 type, uint32 size)
{
	Mac_memset(scratch + PB, 0, 104);
	WriteMacInt16(scratch + PB + 24, database);			// ioDTRefNum
	WriteMacInt32(scratch + PB + 32, scratch + ICON);	// ioDTBuffer
	WriteMacInt32(scratch + PB + 36, size);				// ioDTReqCount
	WriteMacInt8(scratch + PB + 45, type);				// ioIconType
	WriteMacInt32(scratch + PB + 52, ReadMacInt32(scratch + INFO + 20));	// creator
	WriteMacInt32(scratch + PB + 56, ReadMacInt32(scratch + INFO + 16));	// file type
	return desktop_manager(regs, 0x23);
}

/* The colours of the guest's standard 8-bit palette. */
static uint32 colour(uint8 index)
{
	static const uint8 ramp[] = { 0xee, 0xdd, 0xbb, 0xaa, 0x88, 0x77, 0x55, 0x44, 0x22, 0x11 };

	if (index < 215)
		return (uint32)(5 - index / 36) * 0x330000
			| (uint32)(5 - index / 6 % 6) * 0x3300 | (uint32)(5 - index % 6) * 0x33;
	if (index == 255)
		return 0;
	const uint32 v = ramp[(index - 215) % 10];
	switch ((index - 215) / 10) {
	case 0: return v << 16;
	case 1: return v << 8;
	case 2: return v;
	}
	return v * 0x010101;
}

static void read_icon(const M68kRegisters *regs, BlueEmuApp &app)
{
	Mac_memset(scratch + PB, 0, 104);
	WriteMacInt16(scratch + PB + 22, ReadMacInt16(scratch + SPEC));	// ioVRefNum
	if (!desktop_manager(regs, 0x20))
		return;
	const int16 database = ReadMacInt16(scratch + PB + 24);

	// The black and white icon and its mask, which every icon has
	if (!get_icon(regs, database, 1, 256))
		return;
	uint8 bits[256];
	Mac2Host_memcpy(bits, scratch + ICON, sizeof(bits));
	const bool colours = get_icon(regs, database, 3, 1024);

	for (int i = 0; i < 1024; i++) {
		const int bit = 0x80 >> (i % 8);
		if (!(bits[128 + i / 8] & bit))
			continue;
		app.icon[i] = 0xff000000 | (colours ? colour(ReadMacInt8(scratch + ICON + i))
			: (bits[i / 8] & bit) ? 0 : 0xffffff);
	}
}

/* Asks a program to quit, as the Finder does when the guest shuts down. */
static void quit(const M68kRegisters *regs, uint64_t app)
{
	WriteMacInt32(scratch + PSN, app >> 32);
	WriteMacInt32(scratch + PSN + 4, (uint32)app);
	Mac_memset(scratch + TARGET, 0, SIZE - TARGET);
	BlueEmuSendQuit(regs, scratch + PSN, scratch + TARGET, scratch + EVENT, scratch + REPLY);
}

void BlueEmuAppsHook(const M68kRegisters *regs)
{
	static uint32 last = 0;				// Guest Ticks
	static std::map<uint64_t, BlueEmuApp> known;

	if (scratch == 0)
		scratch = SheepMem::ReserveProc(SIZE);

	pthread_mutex_lock(&mutex);
	std::deque<uint64_t> front, quits;
	front.swap(to_front);
	quits.swap(to_quit);
	pthread_mutex_unlock(&mutex);
	for (size_t i = 0; i < quits.size(); i++)
		quit(regs, quits[i]);
	if (!front.empty()) {
		WriteMacInt32(scratch + PSN, front.back() >> 32);
		WriteMacInt32(scratch + PSN + 4, (uint32)front.back());
		BlueEmuSetFront(regs, scratch + PSN);
	}

	const uint32 ticks = ReadMacInt32(0x16a);
	if (ticks - last < 60)
		return;
	last = ticks;

	std::vector<BlueEmuApp> now;
	std::map<uint64_t, BlueEmuApp> kept;
	Mac_memset(scratch + PSN, 0, 8);		// kNoProcess: from the first one
	while (now.size() < BlueEmuAppMax && next_process(regs)) {
		if (!process_information(regs))
			continue;
		// Not those without windows of their own, nor the Finder
		if ((ReadMacInt32(scratch + INFO + 24) & 0x400)		// modeOnlyBackground
			|| ReadMacInt32(scratch + INFO + 16) == FOURCC('F','N','D','R'))
			continue;
		const uint64_t id = (uint64_t)ReadMacInt32(scratch + PSN) << 32
			| ReadMacInt32(scratch + PSN + 4);
		std::map<uint64_t, BlueEmuApp>::iterator found = known.find(id);
		BlueEmuApp app;
		if (found != known.end()) {
			app = found->second;
		} else {
			memset(&app, 0, sizeof(app));
			app.id = id;
			int length = ReadMacInt8(scratch + NAME);
			if (length > (int)sizeof(app.name) - 1)
				length = sizeof(app.name) - 1;
			Mac2Host_memcpy(app.name, scratch + NAME + 1, length);
			// read_icon() overwrites nothing that next_process() needs
			read_icon(regs, app);
		}
		kept[id] = app;
		now.push_back(app);
	}
	known.swap(kept);

	pthread_mutex_lock(&mutex);
	running.swap(now);
	pthread_mutex_unlock(&mutex);
}
