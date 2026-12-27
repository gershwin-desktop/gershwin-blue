/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * Web and mail links asked for in the guest, for the host's programs to open.
 *
 * Programs open a link through Internet Config, which sends a "get URL" Apple
 * event to the helper chosen for its scheme.  Once the Finder is up, it is made
 * that helper for http, https and mailto, and given a handler for the event,
 * which keeps the link for BlueEmuLink().  Nothing is installed: the handler is
 * a few instructions in the emulator's own memory.
 */

#include "sysdeps.h"

#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <deque>
#include <string>

#include "cpu_emulation.h"
#include "emul_op.h"
#include "macos_util.h"
#include "main.h"
#include "thunks.h"

#include "BlueEmu.h"

/* In open_blue.cpp. */
extern bool BlueEmuInFinder(const M68kRegisters *regs);

static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static std::deque<std::string> links;

uint32_t BlueEmuLink(char *out, uint32_t max)
{
	uint32_t n = 0;
	pthread_mutex_lock(&mutex);
	if (!links.empty()) {
		n = links.front().size() < max ? links.front().size() : max;
		memcpy(out, links.front().data(), n);
		links.pop_front();
	}
	pthread_mutex_unlock(&mutex);
	return n;
}

/* The handler's data in guest memory, which it gets as its refcon. */
enum {
	PENDING = 0,		// a byte: set when URL holds a new link
	TYPE = 4,
	LENGTH = 8,
	URL = 12,
	MAX_URL = 2047,
	DATA = URL + MAX_URL + 1
};

/* Pascal: OSErr handler(const AppleEvent *, AppleEvent *reply, long refcon) */
static const uint8 handler_template[] = {
	0x20, 0x6f, 0x00, 0x04,					// movea.l	4(sp),a0		refcon
	0x22, 0x6f, 0x00, 0x0c,					// movea.l	12(sp),a1		event
	0x55, 0x8f,								// subq.l	#2,sp			result
	0x2f, 0x09,								// move.l	a1,-(sp)
	0x2f, 0x3c, '-', '-', '-', '-',			// move.l	#keyDirectObject,-(sp)
	0x2f, 0x3c, 'T', 'E', 'X', 'T',			// move.l	#typeChar,-(sp)
	0x48, 0x68, 0x00, TYPE,					// pea		TYPE(a0)
	0x48, 0x68, 0x00, URL,					// pea		URL(a0)
	0x2f, 0x3c, 0x00, 0x00, MAX_URL >> 8, MAX_URL & 0xff,
	0x48, 0x68, 0x00, LENGTH,				// pea		LENGTH(a0)
	0x30, 0x3c, 0x0e, 0x11,					// move.w	#$0e11,d0		AEGetParamPtr
	0xa8, 0x16,								// _Pack8
	0x30, 0x1f,								// move.w	(sp)+,d0
	0x66, 0x06,								// bne.s	done
	0x20, 0x6f, 0x00, 0x04,					// movea.l	4(sp),a0
	0x50, 0xd0,								// st		(a0)
	0x3f, 0x40, 0x00, 0x10,					// done: move.w d0,16(sp)
	0x20, 0x5f,								// movea.l	(sp)+,a0
	0x4f, 0xef, 0x00, 0x0c,					// lea		12(sp),sp
	0x4e, 0xd0								// jmp		(a0)
};

/*
 * The routines of Internet Config, a shared library of the guest.  Looked for
 * here rather than with FindLibSymbol(), which calls the Code Fragment Manager
 * with whatever is in the registers it does not set.
 */
static bool find_routines(const M68kRegisters *regs, const char *const *name,
						  uint32 *routine, int count)
{
	static const uint8 library_template[] = {
		0x55, 0x8f,							// subq.l	#2,sp
		0x2f, 0x08,							// move.l	a0,-(sp)		name
		0x2f, 0x3c, 'p', 'w', 'p', 'c',		// move.l	#'pwpc',-(sp)
		0x2f, 0x3c, 0x00, 0x00, 0x00, 0x01,	// move.l	#kReferenceCFrag,-(sp)
		0x2f, 0x09,							// move.l	a1,-(sp)		connection
		0x2f, 0x0a,							// move.l	a2,-(sp)		main
		0x2f, 0x0b,							// move.l	a3,-(sp)		error name
		0x3f, 0x3c, 0x00, 0x01,				// (GetSharedLibrary)
		0xaa, 0x5a,							// _CFMDispatch
		0x30, 0x1f,							// move.w	(sp)+,d0
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	static const uint8 symbol_template[] = {
		0x55, 0x8f,							// subq.l	#2,sp
		0x2f, 0x00,							// move.l	d0,-(sp)		connection
		0x2f, 0x08,							// move.l	a0,-(sp)		name
		0x2f, 0x09,							// move.l	a1,-(sp)		address
		0x2f, 0x0a,							// move.l	a2,-(sp)		class
		0x3f, 0x3c, 0x00, 0x05,				// (FindSymbol)
		0xaa, 0x5a,							// _CFMDispatch
		0x30, 0x1f,							// move.w	(sp)+,d0
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	BUILD_SHEEPSHAVER_PROCEDURE(library);
	BUILD_SHEEPSHAVER_PROCEDURE(symbol);

	SheepVar string(32), connection(4), address(4), kind(4), problem(256);
	Host2Mac_memcpy(string.addr(), "\026ICAp;InternetConfigLib", 23);
	M68kRegisters r = *regs;
	r.a[0] = string.addr();
	r.a[1] = connection.addr();
	r.a[2] = address.addr();
	r.a[3] = problem.addr();
	Execute68k(library, &r);
	if ((r.d[0] & 0xffff) != 0) {
		fprintf(stderr, "Blue: InternetConfigLib: error %d\n", (int16)r.d[0]);
		return false;
	}
	for (int i = 0; i < count; i++) {
		const size_t length = strlen(name[i]);
		WriteMacInt8(string.addr(), length);
		Host2Mac_memcpy(string.addr() + 1, name[i], length);
		WriteMacInt32(address.addr(), 0);
		r = *regs;
		r.d[0] = ReadMacInt32(connection.addr());
		r.a[0] = string.addr();
		r.a[1] = address.addr();
		r.a[2] = kind.addr();
		Execute68k(symbol, &r);
		routine[i] = ReadMacInt32(address.addr());
		if ((r.d[0] & 0xffff) != 0 || routine[i] == 0)
			return false;
	}
	return true;
}

/*
 * Calls one of those PowerPC routines as a 68k program would, through the
 * Mixed Mode Manager, with longs for its arguments and its result.
 */
static int32 call(const M68kRegisters *regs, uint32 routine, int count, const uint32 *values)
{
	static const uint8 call_template[] = {
		0x59, 0x8f,					// subq.l	#4,sp			result
		0x3f, 0x1a,					// next: move.w (a2)+,-(sp)
		0x51, 0xc9, 0xff, 0xfc,		// dbra		d1,next
		0x4e, 0x93,					// jsr		(a3)
		0x20, 0x1f,					// move.l	(sp)+,d0
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	BUILD_SHEEPSHAVER_PROCEDURE(call);
	static uint32 area = 0;			// a routine descriptor, then the words
	if (area == 0)
		area = SheepMem::ReserveProc(32 + 4 * 6);

	uint32 info = 0x30;				// Pascal, a long result
	for (int i = 0; i < count; i++) {
		info |= 3 << (6 + 2 * i);	// a long
		// The stack grows down: a long's low word goes first
		WriteMacInt16(area + 32 + 4 * i, values[i]);
		WriteMacInt16(area + 34 + 4 * i, values[i] >> 16);
	}
	Mac_memset(area, 0, 32);
	WriteMacInt16(area, 0xaafe);	// a routine descriptor
	WriteMacInt8(area + 2, 7);		// its version
	WriteMacInt32(area + 12, info);
	WriteMacInt8(area + 17, 1);		// PowerPC code
	WriteMacInt32(area + 20, routine);

	M68kRegisters r = *regs;
	r.a[2] = area + 32;
	r.a[3] = area;
	r.d[1] = 2 * count - 1;
	Execute68k(call, &r);
	return r.d[0];
}

/* Makes the Finder the helper for the schemes the host is to open. */
static bool choose_helper(const M68kRegisters *regs)
{
	static const char *const name[] = { "ICStart", "ICStop", "ICBegin", "ICEnd", "ICSetPref",
		"ICFindConfigFile" };
	uint32 routine[6];
	if (!find_routines(regs, name, routine, 6))
		return false;
	const uint32 start = routine[0], stop = routine[1], begin = routine[2],
		end = routine[3], set = routine[4], find = routine[5];

	SheepVar32 instance(0);
	SheepVar app(68), key(32);
	// ICAppSpec: the Finder's signature and name
	WriteMacInt32(app.addr(), FOURCC('M','A','C','S'));
	Host2Mac_memcpy(app.addr() + 4, "\006Finder", 7);
	const uint32 a[] = { instance.addr(), FOURCC('M','A','C','S') };
	int32 error = call(regs, start, 2, a);
	if (error != 0) {
		fprintf(stderr, "Blue: ICStart: error %d\n", error);
		return false;
	}
	bool done = false;
	const uint32 it = instance.value();
	// The person's own settings file, which ICBegin() reads
	const uint32 f[] = { it, 0, 0 };
	call(regs, find, 3, f);
	const uint32 b[] = { it, 2 /* read and write */ };
	error = call(regs, begin, 2, b);
	if (error == 0) {
		static const char *const scheme[] = { "http", "https", "mailto" };
		done = true;
		for (int i = 0; i < 3; i++) {
			// "Helper" and a bullet, then the scheme
			const std::string pref = std::string("Helper\xa5") + scheme[i];
			WriteMacInt8(key.addr(), pref.size());
			Host2Mac_memcpy(key.addr() + 1, pref.data(), pref.size());
			const uint32 c[] = { it, key.addr(), 0xffffffff /* attributes as they are */,
				app.addr(), 68 };
			error = call(regs, set, 5, c);
			if (error != 0)
				fprintf(stderr, "Blue: ICSetPref: error %d\n", error);
			done = done && error == 0;
		}
		call(regs, end, 1, &it);
	} else
		fprintf(stderr, "Blue: ICBegin: error %d\n", error);
	call(regs, stop, 1, &it);
	return done;
}

static bool install_handler(const M68kRegisters *regs, uint32 handler, uint32 data)
{
	// AEInstallEventHandler('GURL', 'GURL', handler, data, false)
	static const uint8 install_template[] = {
		0x55, 0x8f,							// subq.l	#2,sp
		0x2f, 0x3c, 'G', 'U', 'R', 'L',		// move.l	#'GURL',-(sp)
		0x2f, 0x3c, 'G', 'U', 'R', 'L',
		0x2f, 0x0a,							// move.l	a2,-(sp)		handler
		0x2f, 0x0b,							// move.l	a3,-(sp)		refcon
		0x42, 0x27,							// clr.b	-(sp)			not for all programs
		0x30, 0x3c, 0x09, 0x1f,				// move.w	#$091f,d0
		0xa8, 0x16,							// _Pack8
		0x30, 0x1f,							// move.w	(sp)+,d0
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	BUILD_SHEEPSHAVER_PROCEDURE(install);
	M68kRegisters r = *regs;
	r.a[2] = handler;
	r.a[3] = data;
	Execute68k(install, &r);
	return (int16)r.d[0] == 0;
}

/* From the guest's event loop (clip_blue.cpp), of whichever program. */
void BlueEmuLinksHook(const M68kRegisters *regs)
{
	static uint32 handler = 0, data = 0;
	static uint32 looked = 0;		// Guest Ticks
	static uint32 since = 0;		// Guest Ticks, when the Finder was first seen
	static bool installed = false;

	if (data != 0 && ReadMacInt8(data + PENDING)) {
		WriteMacInt8(data + PENDING, 0);
		uint32 length = ReadMacInt32(data + LENGTH);
		if (length <= MAX_URL) {
			std::string url(length, 0);
			if (length)
				Mac2Host_memcpy(&url[0], data + URL, length);
			pthread_mutex_lock(&mutex);
			if (links.size() < 4)		// a runaway program opens no more
				links.push_back(url);
			pthread_mutex_unlock(&mutex);
		}
	}

	const uint32 ticks = ReadMacInt32(0x16a);
	if (installed || ticks - looked < 60)
		return;
	looked = ticks;
	if (!BlueEmuInFinder(regs))
		return;
	if (since == 0)
		since = ticks | 1;
	// Let the Finder finish starting and set up its own handlers
	if (ticks - since < 180)
		return;
	if (data == 0) {
		data = SheepMem::ReserveProc(DATA);
		WriteMacInt8(data + PENDING, 0);
		handler = SheepProc(handler_template, sizeof(handler_template));
	}
	installed = true;
	if (!install_handler(regs, handler, data))
		fprintf(stderr, "Blue: links will open in the guest: no handler\n");
	else if (!choose_helper(regs))
		fprintf(stderr, "Blue: links will open in the guest: its settings could not be changed\n");
}
