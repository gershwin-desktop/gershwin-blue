/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * What Blue has the guest do: select a window, open a file, take over the
 * host's clipboard.
 *
 * The Toolbox may only be called where an application may call it, so a
 * routine of ours is put in the GetNextEvent filter (jGNEFilter), which the
 * Event Manager calls whenever an application fetches an event.  It runs the
 * EMUL_OP of patches/0002, and BlueGuestEvent() then calls the Toolbox with
 * that application's registers.
 */

#include "sysdeps.h"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <assert.h>
#include <deque>
#include <map>
#include <string>

#include "cpu_emulation.h"
#include "emul_op.h"
#include "main.h"

#include "blue.h"
#include "BlueGuestApps.h"

/* Low memory. */
enum { Ticks = 0x016a, jGNEFilter = 0x029a, CurApName = 0x0910, CrsrState = 0x08d0,
       LayerPtr = 0x0a90, MenuList = 0x0a1c };

/* Our block in the guest's system heap. */
enum {
	FILTER = 0,     /* the event filter */
	CODE = 16,      /* a call being made */
	NAME = 144,     /* Str255 */
	SPEC = 400,     /* FSSpec, 70 bytes */
	PSN = 472,      /* two serial numbers, 8 bytes each */
	OTHER = 480,
	INFO = 488,     /* ProcessInfoRec, 60 bytes */
	SIGNATURE = 548,
	TARGET = 552,   /* AEDescs, 8 bytes each */
	LIST = 560,
	ITEM = 568,
	EVENT = 576,
	REPLY = 584,
	SAME = 592,
	SIZE = 600
};

/* A second block, for BlueGuestApps.cpp's code and data. */
enum { APPS_SIZE = 16384 };

static uint32 block = 0;
static uint32 apps = 0, apps_used = 0;
static std::map<const uint8 *, uint32> procedures;
static bool finder_ready = false;
static bool installed = false;

static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static std::deque<std::string> wanted;          /* files to open */
static uint32_t select_window = 0, select_layer = 0, select_until = 0;

/* Only the emulation thread uses these. */
static std::map<uint32, std::pair<uint32, uint32> > processes;  /* by layer */

static bool logging(void)
{
	static const bool on = getenv("BLUE_BASILISK_LOG") != NULL;
	return on;
}

uint32 SheepMem::ReserveProc(uint32 size)
{
	const uint32 at = apps + apps_used;

	apps_used += (size + 3) & ~3u;
	assert(apps_used <= APPS_SIZE);
	return at;
}

uint32 BlueProcedure(const uint8 *code, uint32 size)
{
	uint32 &at = procedures[code];

	if (at == 0) {
		at = SheepMem::ReserveProc(size);
		Host2Mac_memcpy(at, code, size);
	}
	return at;
}

void BlueEmuOpen(const char *macPath)
{
	if (macPath == NULL || macPath[0] == 0)
		return;
	pthread_mutex_lock(&mutex);
	wanted.push_back(std::string(macPath).substr(0, 255));
	pthread_mutex_unlock(&mutex);
}

static std::deque<std::pair<uint64_t, std::string> > given;
static volatile uint32_t beats = 0;

uint32_t BlueEmuHeartbeat(void)
{
	return beats;
}

/* A document for a program that runs, by its serial number. */
void BlueEmuOpenIn(uint64_t program, const char *macPath)
{
	if (macPath == NULL || macPath[0] == 0)
		return;
	pthread_mutex_lock(&mutex);
	given.push_back(std::make_pair(program, std::string(macPath).substr(0, 255)));
	pthread_mutex_unlock(&mutex);
}

void BlueEmuSelectWindow(uint32_t address, uint32_t layer)
{
	pthread_mutex_lock(&mutex);
	select_window = address;
	select_layer = layer;
	select_until = 0;
	pthread_mutex_unlock(&mutex);
}


/*
 *  Calling the Toolbox
 */

/* One word or long to push, in the order of the declaration. */
struct Arg { uint32 value; bool isLong; };
static Arg L(uint32 v) { const Arg a = { v, true }; return a; }
static Arg W(uint32 v) { const Arg a = { v, false }; return a; }

/*
 * A trap with its parameters on the stack and a result of `result` bytes
 * (0, 2 or 4) below them.  `d0` is its selector, or -1.
 */
static uint32 toolbox(const M68kRegisters *regs, uint16 trap, int result, int d0,
                      int count, const Arg *args)
{
	uint32 at = block + CODE;
	M68kRegisters r = *regs;

	if (result > 0) {
		WriteMacInt16(at, result == 2 ? 0x558f : 0x598f);	// subq.l #result,sp
		at += 2;
	}
	for (int i = 0; i < count; i++) {
		WriteMacInt16(at, args[i].isLong ? 0x2f3c : 0x3f3c);	// move.x #value,-(sp)
		at += 2;
		if (args[i].isLong) {
			WriteMacInt32(at, args[i].value);
			at += 4;
		} else {
			WriteMacInt16(at, args[i].value);
			at += 2;
		}
	}
	if (d0 >= 0) {
		WriteMacInt16(at, 0x303c);		// move.w #selector,d0
		WriteMacInt16(at + 2, d0);
		at += 4;
	}
	WriteMacInt16(at, trap);
	at += 2;
	if (result > 0) {
		WriteMacInt16(at, result == 2 ? 0x301f : 0x201f);	// move (sp)+,d0
		at += 2;
	}
	WriteMacInt16(at, M68K_RTS);
	Execute68k(block + CODE, &r);
	return result == 2 ? (r.d[0] & 0xffff) : r.d[0];
}

#define CALL(trap, result, d0, ...) \
	({ const Arg args_[] = { __VA_ARGS__ }; \
	   toolbox(regs, trap, result, d0, sizeof(args_) / sizeof(args_[0]), args_); })

enum { OSDispatch = 0xa88f, HighLevelFSDispatch = 0xaa52, Pack8 = 0xa816,
       SelectWindow = 0xa91f, ZeroScrapTrap = 0xa9fc, PutScrapTrap = 0xa9fe,
       HideCursor = 0xa852 };

/* The Process Manager's calls; their selector goes on the stack. */
static bool current_process(const M68kRegisters *regs, uint32 psn)
{
	return CALL(OSDispatch, 2, -1, L(psn), W(0x37)) == 0;
}

static void set_front(const M68kRegisters *regs, uint32 hi, uint32 lo)
{
	WriteMacInt32(block + OTHER, hi);
	WriteMacInt32(block + OTHER + 4, lo);
	CALL(OSDispatch, 2, -1, L(block + OTHER), W(0x3b));
}

static bool is_front(const M68kRegisters *regs)
{
	Mac_memset(block + OTHER, 0, 8);
	/* GetFrontProcess takes a -1 before its selector. */
	return CALL(OSDispatch, 2, -1, L(block + OTHER), L(0xffffffff), W(0x39)) == 0
		&& current_process(regs, block + PSN)
		&& ReadMacInt32(block + OTHER) == ReadMacInt32(block + PSN)
		&& ReadMacInt32(block + OTHER + 4) == ReadMacInt32(block + PSN + 4);
}

static bool is_finder(const M68kRegisters *regs)
{
	if (!current_process(regs, block + PSN))
		return false;
	Mac_memset(block + INFO, 0, 60);
	WriteMacInt32(block + INFO, 60);	// processInfoLength, no name or file
	return CALL(OSDispatch, 2, -1, L(block + PSN), L(block + INFO), W(0x3a)) == 0
		&& ReadMacInt32(block + INFO + 16) == 0x464e4452	// 'FNDR'
		&& ReadMacInt32(block + INFO + 20) == 0x4d414353;	// 'MACS'
}


/* For BlueGuestApps.cpp. */
void BlueEmuSetFront(const M68kRegisters *regs, uint32 psn)
{
	set_front(regs, ReadMacInt32(psn), ReadMacInt32(psn + 4));
}

/* The "quit" Apple event, to the program with the serial number at psn. */
void BlueEmuSendQuit(const M68kRegisters *regs, uint32 psn, uint32 target,
                     uint32 event, uint32 reply)
{
	// AECreateDesc(typeProcessSerialNumber, psn, 8, &target)
	if (CALL(Pack8, 2, 0x0825, L(0x70736e20), L(psn), L(8), L(target)) != 0)
		return;
	// AECreateAppleEvent('aevt', 'quit', &target, kAutoGenerateReturnID, kAnyTransactionID, &event)
	if (CALL(Pack8, 2, 0x0b14, L(0x61657674), L(0x71756974), L(target), W(0xffff), L(0), L(event)) == 0) {
		// AESend(&event, &reply, kAENoReply, kAENormalPriority, kAEDefaultTimeout, NULL, NULL)
		CALL(Pack8, 2, 0x0d17, L(event), L(reply), L(1), W(0), L(0xffffffff), L(0), L(0));
		CALL(Pack8, 2, 0x0204, L(event));		// AEDisposeDesc
	}
	CALL(Pack8, 2, 0x0204, L(target));
}

/*
 *  Opening a file: an "open documents" Apple event to the Finder, as if the
 *  user had opened the item on its desktop.
 */

/* An "open documents" event to the Finder, or to `program` when not 0. */
static int16 open_path(const M68kRegisters *regs, const std::string &path,
                       uint64_t program = 0)
{
	WriteMacInt8(block + NAME, path.size());
	Host2Mac_memcpy(block + NAME + 1, path.data(), path.size());
	// FSMakeFSSpec
	int16 error = CALL(HighLevelFSDispatch, 2, 1, W(0), L(0), L(block + NAME), L(block + SPEC));
	if (error != 0)
		return error;

	const uint32 target = block + TARGET, list = block + LIST, item = block + ITEM,
		event = block + EVENT, reply = block + REPLY;
	Mac_memset(target, 0, SAME - TARGET);
	WriteMacInt32(block + SIGNATURE, 0x4d414353);	// 'MACS'

	// AECreateDesc(typeApplSignature, &'MACS', 4, &target), or
	// AECreateDesc(typeProcessSerialNumber, psn, 8, &target)
	if (program != 0) {
		WriteMacInt32(block + PSN, program >> 32);
		WriteMacInt32(block + PSN + 4, (uint32)program);
		error = CALL(Pack8, 2, 0x0825, L(0x70736e20), L(block + PSN), L(8), L(target));
	} else
		error = CALL(Pack8, 2, 0x0825, L(0x7369676e), L(block + SIGNATURE), L(4), L(target));
	// AECreateList(NULL, 0, false, &list)
	if (error == 0)
		error = CALL(Pack8, 2, 0x0706, L(0), L(0), W(0), L(list));
	// AECreateDesc(typeFSS, &spec, 70, &item)
	if (error == 0)
		error = CALL(Pack8, 2, 0x0825, L(0x66737320), L(block + SPEC), L(70), L(item));
	// AEPutDesc(&list, 0, &item)
	if (error == 0)
		error = CALL(Pack8, 2, 0x0609, L(list), L(0), L(item));
	// AECreateAppleEvent('aevt', 'odoc', &target, kAutoGenerateReturnID, kAnyTransactionID, &event)
	if (error == 0)
		error = CALL(Pack8, 2, 0x0b14, L(0x61657674), L(0x6f646f63), L(target), W(0xffff), L(0), L(event));
	// AEPutParamDesc(&event, keyDirectObject, &list)
	if (error == 0)
		error = CALL(Pack8, 2, 0x0610, L(event), L(0x2d2d2d2d), L(list));
	if (error == 0) {
		// So that what it starts comes forward
		set_front(regs, ReadMacInt32(block + PSN), ReadMacInt32(block + PSN + 4));
		// AESend(&event, &reply, kAENoReply, kAENormalPriority, kAEDefaultTimeout, NULL, NULL)
		error = CALL(Pack8, 2, 0x0d17, L(event), L(reply), L(1), W(0), L(0xffffffff), L(0), L(0));
	}

	const uint32 made[] = { target, list, item, event };
	for (int i = 0; i < 4; i++)
		if (ReadMacInt32(made[i] + 4) != 0)		// AEDisposeDesc
			CALL(Pack8, 2, 0x0204, L(made[i]));
	return error;
}


/*
 *  The host's clipboard
 */

static void put_text(const M68kRegisters *regs, const std::string &text)
{
	M68kRegisters r = *regs;
	r.d[0] = text.size() + 1;
	Execute68kTrap(0xa71e, &r);		// NewPtrSysClear
	const uint32 area = r.a[0];
	if (area == 0)
		return;
	Host2Mac_memcpy(area, text.data(), text.size());

	BlueClipboardPutting(true);
	toolbox(regs, ZeroScrapTrap, 4, -1, 0, NULL);
	CALL(PutScrapTrap, 4, -1, L(text.size()), L(0x54455854), L(area));
	BlueClipboardPutting(false);

	r = *regs;
	r.a[0] = area;
	Execute68kTrap(0xa01f, &r);		// DisposePtr
}


/*
 *  From the event filter
 */

/* The application fetching this event is the Finder or not; requests to open
   files wait for it. */
static void open_waiting(const M68kRegisters *regs)
{
	static uint32 finderSince = 0, asked = 0;
	static uint32 finderHi = 0, finderLo = 0;

	pthread_mutex_lock(&mutex);
	const bool idle = wanted.empty();
	pthread_mutex_unlock(&mutex);
	if (idle && finder_ready)
		return;

	const uint32 ticks = ReadMacInt32(Ticks);
	if (!is_finder(regs)) {
		// In the background the Finder may not fetch an event for a long
		// time: bring it forward, at most once a second
		if (finder_ready && !idle && ticks - asked >= 60) {
			asked = ticks;
			set_front(regs, finderHi, finderLo);
		}
		return;
	}
	finderHi = ReadMacInt32(block + PSN);
	finderLo = ReadMacInt32(block + PSN + 4);
	if (!finder_ready) {
		// Not while it is still starting, when it may be in a dialog and
		// has no menus yet
		const uint32 menus = ReadMacInt32(MenuList) & 0x7fffffff;
		if (menus == 0 || ReadMacInt16(ReadMacInt32(menus) & 0x7fffffff) == 0)
			return;
		// Give the Finder two seconds to finish starting
		if (finderSince == 0)
			finderSince = ticks | 1;
		if (ticks - finderSince < 120)
			return;
		finder_ready = true;
	}

	static uint32 again = 0, tries = 0;
	if (tries != 0 && (int32)(ticks - again) < 0)
		return;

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
	/* The shared volume is mounted a little after the Finder first runs. */
	if (error == -35 && tries < 30) {		// nsvErr
		tries++;
		again = ReadMacInt32(Ticks) + 60;
		pthread_mutex_lock(&mutex);
		wanted.push_front(path);
		pthread_mutex_unlock(&mutex);
		return;
	}
	tries = 0;
	if (error != 0)
		fprintf(stderr, "Blue: could not open '%s' (Mac OS error %d)\n", path.c_str(), error);
}

static void select_waiting(const M68kRegisters *regs, uint32 layer)
{
	pthread_mutex_lock(&mutex);
	const uint32_t window = select_window, owner = select_layer;
	if (window != 0 && select_until == 0)
		select_until = ReadMacInt32(Ticks) + 180;
	else if (window != 0 && (int32)(ReadMacInt32(Ticks) - select_until) > 0)
		select_window = 0;
	pthread_mutex_unlock(&mutex);
	if (window == 0)
		return;

	if (layer != owner) {
		static uint32 last = 0;
		std::map<uint32, std::pair<uint32, uint32> >::iterator it = processes.find(owner);
		const uint32 ticks = ReadMacInt32(Ticks);

		if (it != processes.end() && ticks - last >= 30) {
			last = ticks;
			set_front(regs, it->second.first, it->second.second);
		}
		return;
	}
	pthread_mutex_lock(&mutex);
	if (select_window == window)
		select_window = 0;
	pthread_mutex_unlock(&mutex);
	CALL(SelectWindow, 0, -1, L(window));
}

void BlueGuestEvent(const M68kRegisters *regs)
{
	static bool busy = false;

	/* Calls made from here fetch events themselves at times. */
	if (busy || block == 0 || apps == 0)
		return;
	busy = true;

	/* The host's pointer is the one that shows.  A hidden Mac pointer is
	   not drawn into the windows' pictures. */
	if ((int16)ReadMacInt16(CrsrState) >= 0)
		toolbox(regs, HideCursor, 0, -1, 0, NULL);

	const uint32 layer = ReadMacInt32(LayerPtr) & 0x7fffffff;
	static uint32 learnt = 0, learntAt = 0;
	const uint32 ticks = ReadMacInt32(Ticks);
	if (layer != learnt || ticks - learntAt > 120) {
		learnt = layer;
		learntAt = ticks;
		if (current_process(regs, block + PSN)) {
			processes[layer] = std::make_pair(ReadMacInt32(block + PSN), ReadMacInt32(block + PSN + 4));
			if (logging())
				fprintf(stderr, "Blue: layer %08x process %08x.%08x '%.*s'\n", layer,
					processes[layer].first, processes[layer].second,
					(int)ReadMacInt8(CurApName), (const char *)Mac2HostAddr(CurApName + 1));
		}
	}

	if (finder_ready) {
		beats++;
		BlueEmuAppsHook(regs);
		std::pair<uint64_t, std::string> document;
		pthread_mutex_lock(&mutex);
		if (!given.empty()) {
			document = given.front();
			given.pop_front();
		}
		pthread_mutex_unlock(&mutex);
		if (document.first != 0) {
			const int16 failed = open_path(regs, document.second, document.first);
			if (failed != 0)
				fprintf(stderr, "Blue: could not open '%s' with its program (Mac OS error %d)\n",
						document.second.c_str(), failed);
		}
	}
	open_waiting(regs);
	select_waiting(regs, layer);

	std::string text;
	/* A background application's scrap does not reach the others. */
	if (BlueClipboardWaiting() && is_front(regs) && BlueClipboardTake(text))
		put_text(regs, text);
	busy = false;
}


/*
 *  Installing
 */

void BlueGuestInstall(void)
{
	M68kRegisters r;

	memset(&r, 0, sizeof(r));
	r.d[0] = SIZE;
	Execute68kTrap(0xa71e, &r);		// NewPtrSysClear
	block = r.a[0];
	r.d[0] = APPS_SIZE;
	Execute68kTrap(0xa71e, &r);
	apps = r.a[0];
	apps_used = 0;
	procedures.clear();
	BlueEmuAppsReset();
	finder_ready = false;
	installed = false;
	processes.clear();
	BlueWindowsForget();
}

/* The system and its extensions set the filter as they load, so ours goes in
   once the Finder runs. */
void BlueGuestTick(void)
{
	char name[7];

	if (installed || block == 0 || !BlueGuestRead(CurApName, name, sizeof(name))
	    || memcmp(name, "\006Finder", 7) != 0)
		return;
	const uint32 before = ReadMacInt32(jGNEFilter);
	WriteMacInt16(block + FILTER, M68K_EMUL_OP_BLUE_EVENT);
	if (before != 0) {
		WriteMacInt16(block + FILTER + 2, M68K_JMP);
		WriteMacInt32(block + FILTER + 4, before);
	} else
		WriteMacInt16(block + FILTER + 2, M68K_RTS);
	WriteMacInt32(jGNEFilter, block + FILTER);
	installed = true;
}
