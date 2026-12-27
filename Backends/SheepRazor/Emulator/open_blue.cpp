/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * Opening programs and documents in the guest.  Requests queue until the
 * Finder is running and fetching events (patches/0002), and are then handed
 * to it as an "open documents" Apple event, as if the user had opened the
 * items on its desktop: it starts applications, finds a document's creator,
 * opens folders and says so when it cannot.
 */

#include "sysdeps.h"

#include <pthread.h>
#include <stdio.h>
#include <string>
#include <deque>

#include "cpu_emulation.h"
#include "emul_op.h"
#include "macos_util.h"
#include "main.h"
#include "thunks.h"

#include "BlueEmu.h"
#include "BlueGuestApps.h"

static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static std::deque<std::string> wanted;
/* Documents for a program that already runs, by its serial number. */
static std::deque<std::pair<uint64_t, std::string> > given;
static volatile uint32_t beats = 0;

uint32_t BlueEmuHeartbeat(void)
{
	return beats;
}

void BlueEmuOpenIn(uint64_t program, const char *macPath)
{
	if (macPath == NULL || macPath[0] == 0)
		return;
	pthread_mutex_lock(&mutex);
	given.push_back(std::make_pair(program, std::string(macPath).substr(0, 255)));
	pthread_mutex_unlock(&mutex);
}

/* macPath is MacRoman, at most 255 bytes. */
void BlueEmuOpen(const char *macPath)
{
	if (macPath == NULL || macPath[0] == 0)
		return;
	pthread_mutex_lock(&mutex);
	wanted.push_back(std::string(macPath).substr(0, 255));
	pthread_mutex_unlock(&mutex);
}

/* Offsets into the scratch area in guest memory. */
enum {
	NAME = 0,		// Str255
	SPEC = 256,		// FSSpec, 70 bytes
	PSN = 328,
	INFO = 336,		// ProcessInfoRec, 60 bytes
	SIGNATURE = 396,
	TARGET = 400,	// AEDescs, 8 bytes each
	LIST = 408,
	ITEM = 416,
	EVENT = 424,
	REPLY = 432,
	ARGS = 440,		// words to push for a call
	FINDER = 472,	// the Finder's serial number
	SIZE = 480
};
static uint32 scratch = 0;


static int16 run(uint32 code, const M68kRegisters *regs, uint32 a2 = 0, uint32 a3 = 0)
{
	M68kRegisters r = *regs;
	r.a[2] = a2;
	r.a[3] = a3;
	Execute68k(code, &r);
	return (int16)r.d[0];
}

/*
 * One call of the Apple Event Manager: its parameters are pushed in the
 * order of the C declaration.  `sizes` has '4' for a long or pointer and
 * '2' for a word.
 */
static int16 apple_event(const M68kRegisters *regs, uint16 selector,
						 const char *sizes, const uint32 *values)
{
	static const uint8 call_template[] = {
		0x55, 0x8f,					// subq.l	#2,sp			result
		0x3f, 0x1a,					// next: move.w (a2)+,-(sp)
		0x51, 0xc9, 0xff, 0xfc,		// dbra		d1,next
		0x30, 0x02,					// move.w	d2,d0			selector
		0xa8, 0x16,					// _Pack8
		0x30, 0x1f,					// move.w	(sp)+,d0
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	BUILD_SHEEPSHAVER_PROCEDURE(call);

	uint32 words = 0;
	for (int i = 0; sizes[i]; i++) {
		// The stack grows down: a long's low word goes first
		WriteMacInt16(scratch + ARGS + 2 * words++, values[i]);
		if (sizes[i] == '4')
			WriteMacInt16(scratch + ARGS + 2 * words++, values[i] >> 16);
	}
	M68kRegisters r = *regs;
	r.a[2] = scratch + ARGS;
	r.d[1] = words - 1;
	r.d[2] = selector;
	Execute68k(call, &r);
	return (int16)r.d[0];
}

/* Is the program fetching this event the Finder? */
static bool in_finder(const M68kRegisters *regs)
{
	static const uint8 who_template[] = {
		0x55, 0x8f,					// subq.l	#2,sp
		0x2f, 0x0a,					// move.l	a2,-(sp)		serial number
		0x3f, 0x3c, 0x00, 0x37,		// move.w	#$37,-(sp)		GetCurrentProcess
		0xa8, 0x8f,					// _OSDispatch
		0x30, 0x1f,					// move.w	(sp)+,d0
		0x66, 0x10,					// bne.s	done
		0x55, 0x8f,					// subq.l	#2,sp
		0x2f, 0x0a,					// move.l	a2,-(sp)		serial number
		0x2f, 0x0b,					// move.l	a3,-(sp)		information
		0x3f, 0x3c, 0x00, 0x3a,		// move.w	#$3a,-(sp)		GetProcessInformation
		0xa8, 0x8f,					// _OSDispatch
		0x30, 0x1f,					// move.w	(sp)+,d0
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	BUILD_SHEEPSHAVER_PROCEDURE(who);

	Mac_memset(scratch + INFO, 0, 60);
	WriteMacInt32(scratch + INFO, 60);		// processInfoLength, no name or file
	return run(who, regs, scratch + PSN, scratch + INFO) == 0
		&& ReadMacInt32(scratch + INFO + 16) == FOURCC('F','N','D','R')
		&& ReadMacInt32(scratch + INFO + 20) == FOURCC('M','A','C','S');
}

/* For links_blue.cpp; false before the Finder was first found. */
bool BlueEmuInFinder(const M68kRegisters *regs)
{
	return scratch != 0 && in_finder(regs);
}

static void set_front(const M68kRegisters *regs, uint32 psn)
{
	static const uint8 front_template[] = {
		0x55, 0x8f,					// subq.l	#2,sp
		0x2f, 0x0a,					// move.l	a2,-(sp)		serial number
		0x3f, 0x3c, 0x00, 0x3b,		// move.w	#$3b,-(sp)		SetFrontProcess
		0xa8, 0x8f,					// _OSDispatch
		0x30, 0x1f,					// move.w	(sp)+,d0
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	BUILD_SHEEPSHAVER_PROCEDURE(front);
	run(front, regs, psn);
}

/* For BlueGuestApps.cpp. */
void BlueEmuSetFront(const M68kRegisters *regs, uint32 psn)
{
	set_front(regs, psn);
}

/* The "quit" Apple event, to the program with the serial number at psn. */
void BlueEmuSendQuit(const M68kRegisters *regs, uint32 psn, uint32 target,
					 uint32 event, uint32 reply)
{
	if (scratch == 0)
		return;
	// AECreateDesc(typeProcessSerialNumber, psn, 8, &target)
	const uint32 a[] = { FOURCC('p','s','n',' '), psn, 8, target };
	if (apple_event(regs, 0x0825, "4444", a) != 0)
		return;
	// AECreateAppleEvent('aevt', 'quit', &target, kAutoGenerateReturnID, kAnyTransactionID, &event)
	const uint32 b[] = { FOURCC('a','e','v','t'), FOURCC('q','u','i','t'), target, 0xffff, 0, event };
	if (apple_event(regs, 0x0b14, "444244", b) == 0) {
		// AESend(&event, &reply, kAENoReply, kAENormalPriority, kAEDefaultTimeout, NULL, NULL)
		const uint32 c[] = { event, reply, 1, 0, 0xffffffff, 0, 0 };
		apple_event(regs, 0x0d17, "4442444", c);
		apple_event(regs, 0x0204, "4", &event);		// AEDisposeDesc
	}
	apple_event(regs, 0x0204, "4", &target);
}

/* An "open documents" event to the Finder, or to `program` when not 0. */
static int16 open_path(const M68kRegisters *regs, const std::string &path,
					   uint64_t program = 0)
{
	static const uint8 spec_template[] = {
		0x55, 0x8f,					// subq.l	#2,sp			result
		0x42, 0x67,					// clr.w	-(sp)			vRefNum
		0x42, 0xa7,					// clr.l	-(sp)			dirID
		0x2f, 0x0a,					// move.l	a2,-(sp)		path
		0x2f, 0x0b,					// move.l	a3,-(sp)		FSSpec
		0x70, 0x01,					// moveq	#1,d0			FSMakeFSSpec
		0xaa, 0x52,					// _HighLevelFSDispatch
		0x30, 0x1f,					// move.w	(sp)+,d0
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	BUILD_SHEEPSHAVER_PROCEDURE(spec);

	WriteMacInt8(scratch + NAME, path.size());
	Host2Mac_memcpy(scratch + NAME + 1, path.data(), path.size());
	int16 error = run(spec, regs, scratch + NAME, scratch + SPEC);
	if (error != 0)
		return error;

	const uint32 target = scratch + TARGET, list = scratch + LIST,
		item = scratch + ITEM, event = scratch + EVENT, reply = scratch + REPLY;
	Mac_memset(target, 0, ARGS - TARGET);
	WriteMacInt32(scratch + SIGNATURE, FOURCC('M','A','C','S'));

	// AECreateDesc(typeApplSignature, 'MACS', 4, &target), or
	// AECreateDesc(typeProcessSerialNumber, psn, 8, &target)
	uint32 a[] = { FOURCC('s','i','g','n'), scratch + SIGNATURE, 4, target };
	if (program != 0) {
		WriteMacInt32(scratch + PSN, program >> 32);
		WriteMacInt32(scratch + PSN + 4, (uint32)program);
		a[0] = FOURCC('p','s','n',' ');
		a[1] = scratch + PSN;
		a[2] = 8;
	}
	error = apple_event(regs, 0x0825, "4444", a);
	// AECreateList(NULL, 0, false, &list)
	const uint32 b[] = { 0, 0, 0, list };
	if (error == 0)
		error = apple_event(regs, 0x0706, "4424", b);
	// AECreateDesc(typeFSS, &spec, 70, &item)
	const uint32 c[] = { FOURCC('f','s','s',' '), scratch + SPEC, 70, item };
	if (error == 0)
		error = apple_event(regs, 0x0825, "4444", c);
	// AEPutDesc(&list, 0, &item)
	const uint32 d[] = { list, 0, item };
	if (error == 0)
		error = apple_event(regs, 0x0609, "444", d);
	// AECreateAppleEvent('aevt', 'odoc', &target, kAutoGenerateReturnID, kAnyTransactionID, &event)
	const uint32 e[] = { FOURCC('a','e','v','t'), FOURCC('o','d','o','c'), target, 0xffff, 0, event };
	if (error == 0)
		error = apple_event(regs, 0x0b14, "444244", e);
	// AEPutParamDesc(&event, keyDirectObject, &list)
	const uint32 f[] = { event, FOURCC('-','-','-','-'), list };
	if (error == 0)
		error = apple_event(regs, 0x0610, "444", f);
	if (error == 0) {
		set_front(regs, scratch + PSN);	// So that what it starts comes forward
		// AESend(&event, &reply, kAENoReply, kAENormalPriority, kAEDefaultTimeout, NULL, NULL)
		const uint32 g[] = { event, reply, 1, 0, 0xffffffff, 0, 0 };
		error = apple_event(regs, 0x0d17, "4442444", g);
	}

	const uint32 made[] = { target, list, item, event };
	for (int i = 0; i < 4; i++)
		if (ReadMacInt32(made[i] + 4) != 0)		// AEDisposeDesc
			apple_event(regs, 0x0204, "4", &made[i]);
	return error;
}

void BlueEmuEventHook(const M68kRegisters *regs)
{
	static uint32 finderSince = 0;		// Guest Ticks, 0 before the Finder was seen
	static uint32 asked = 0;			// Guest Ticks, when the Finder was asked forward
	static bool ready = false;

	pthread_mutex_lock(&mutex);
	const bool idle = wanted.empty();
	std::pair<uint64_t, std::string> document;
	if (ready && !given.empty()) {
		document = given.front();
		given.pop_front();
	}
	pthread_mutex_unlock(&mutex);
	if (ready) {
		beats++;
		BlueEmuAppsHook(regs);
	}
	if (document.first != 0) {
		if (scratch == 0)
			scratch = SheepMem::ReserveProc(SIZE);
		const int16 failed = open_path(regs, document.second, document.first);
		if (failed != 0)
			fprintf(stderr, "Blue: could not open '%s' with its program (Mac OS error %d)\n",
					document.second.c_str(), failed);
	}
	if (idle && ready)
		return;

	if (scratch == 0)
		scratch = SheepMem::ReserveProc(SIZE);
	if (!in_finder(regs)) {
		// In the background the Finder may not fetch an event for a long
		// time: bring it forward, at most once a second
		const uint32 ticks = ReadMacInt32(0x16a);
		if (ready && !idle && ticks - asked >= 60) {
			asked = ticks;
			set_front(regs, scratch + FINDER);
		}
		return;
	}
	Mac2Mac_memcpy(scratch + FINDER, scratch + PSN, 8);
	if (!ready) {
		// Give the Finder two seconds to finish starting
		const uint32 ticks = ReadMacInt32(0x16a);
		if (finderSince == 0)
			finderSince = ticks | 1;
		if (ticks - finderSince < 120)
			return;
		ready = true;
	}

	// One request per event, so that the Finder gets to act on each
	pthread_mutex_lock(&mutex);
	std::string path;
	if (!wanted.empty()) {
		path = wanted.front();
		wanted.pop_front();
	}
	pthread_mutex_unlock(&mutex);
	if (path.empty())
		return;

	const int16 error = open_path(regs, path);
	if (error != 0)
		fprintf(stderr, "Blue: could not open '%s' (Mac OS error %d)\n", path.c_str(), error);
}
