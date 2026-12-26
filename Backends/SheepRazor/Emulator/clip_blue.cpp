/*
 * Copyright (c) 2026 Simon Peter
 * Driver interface parts follow SheepShaver,
 * (C) 1997-2008 Christian Bauer and Marc Hellwig.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * The text clipboard between Blue and the guest.
 *
 * Guest to host: the ROM's PutScrap() is patched to call in here, and the
 * 'TEXT' flavour is kept for BlueEmuClipboard().
 *
 * Host to guest: BlueEmuSetClipboard() only notes the text.  It is put on
 * the guest's scrap the next time the front application fetches an event
 * (patches/0004), or asks for the scrap itself, where the Scrap Manager may
 * be called.  Text is MacRoman with CR line ends on both sides of this file.
 */

#include "sysdeps.h"

#include <pthread.h>
#include <string.h>
#include <string>

#include "clip.h"
#include "cpu_emulation.h"
#include "emul_op.h"
#include "macos_util.h"
#include "main.h"
#include "thunks.h"

#include "BlueEmu.h"

#define TEXT_TYPE FOURCC('T','E','X','T')
static const uint32 MAX_TEXT = 256 * 1024;

/* Guarded by the mutex. */
static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static std::string guest_text;		// what the guest's scrap last held
static std::string host_text;		// waiting to go to the guest
static bool host_pending = false;
static uint32_t serial = 0;

/* Only the emulation thread uses these. */
static bool putting = false;		// PutScrap() is being called by us
static bool process_manager = false;	// an application has fetched an event


uint32_t BlueEmuClipboardSerial(void)
{
	pthread_mutex_lock(&mutex);
	const uint32_t s = serial;
	pthread_mutex_unlock(&mutex);
	return s;
}

uint32_t BlueEmuClipboard(char *out, uint32_t max)
{
	pthread_mutex_lock(&mutex);
	const uint32_t n = guest_text.size() < max ? guest_text.size() : max;
	memcpy(out, guest_text.data(), n);
	pthread_mutex_unlock(&mutex);
	return n;
}

void BlueEmuSetClipboard(const char *text, uint32_t length)
{
	pthread_mutex_lock(&mutex);
	host_text.assign(text, length < MAX_TEXT ? length : MAX_TEXT);
	host_pending = true;
	pthread_mutex_unlock(&mutex);
}


/*
 *  Putting the waiting text on the guest's scrap
 */

static bool is_front_process(const M68kRegisters *regs)
{
	static const uint8 front_template[] = {
		0x55, 0x8f,					// subq.l	#2,sp			result
		0x2f, 0x0a,					// move.l	a2,-(sp)		front PSN
		0x70, 0xff,					// moveq	#-1,d0
		0x2f, 0x00,					// move.l	d0,-(sp)
		0x3f, 0x3c, 0x00, 0x39,		// move.w	#$39,-(sp)		GetFrontProcess
		0xa8, 0x8f,					// _OSDispatch
		0x30, 0x1f,					// move.w	(sp)+,d0
		0x66, 0x0c,					// bne.s	done
		0x55, 0x8f,					// subq.l	#2,sp
		0x2f, 0x0b,					// move.l	a3,-(sp)		current PSN
		0x3f, 0x3c, 0x00, 0x37,		// move.w	#$37,-(sp)		GetCurrentProcess
		0xa8, 0x8f,					// _OSDispatch
		0x30, 0x1f,					// move.w	(sp)+,d0
		M68K_RTS >> 8, M68K_RTS & 0xff	// done:
	};
	static uint32 psn = 0;
	if (psn == 0)
		psn = SheepMem::ReserveProc(16);
	BUILD_SHEEPSHAVER_PROCEDURE(front);

	Mac_memset(psn, 0, 16);
	M68kRegisters r = *regs;
	r.a[2] = psn;
	r.a[3] = psn + 8;
	Execute68k(front, &r);
	return (r.d[0] & 0xffff) == 0
		&& ReadMacInt32(psn) == ReadMacInt32(psn + 8)
		&& ReadMacInt32(psn + 4) == ReadMacInt32(psn + 12);
}

static void put_waiting_text(const M68kRegisters *regs)
{
	static const uint8 put_template[] = {
		0x59, 0x8f,					// subq.l	#4,sp			result
		0xa9, 0xfc,					// _ZeroScrap
		0x2f, 0x0a,					// move.l	a2,-(sp)		length
		0x2f, 0x3c, 'T', 'E', 'X', 'T',	// move.l	#'TEXT',-(sp)
		0x2f, 0x0b,					// move.l	a3,-(sp)		text
		0xa9, 0xfe,					// _PutScrap
		0x58, 0x8f,					// addq.l	#4,sp
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	BUILD_SHEEPSHAVER_PROCEDURE(put);

	pthread_mutex_lock(&mutex);
	const std::string text = host_text;
	host_pending = false;
	guest_text = text;				// so that it is not taken for a guest copy
	pthread_mutex_unlock(&mutex);

	M68kRegisters r = *regs;
	r.d[0] = text.size() + 1;
	Execute68kTrap(0xa71e, &r);		// NewPtrSysClear
	const uint32 area = r.a[0];
	if (area == 0)
		return;
	Host2Mac_memcpy(area, text.data(), text.size());

	r = *regs;
	r.a[2] = text.size();
	r.a[3] = area;
	putting = true;
	Execute68k(put, &r);
	putting = false;

	r = *regs;
	r.a[0] = area;
	Execute68kTrap(0xa01f, &r);		// DisposePtr
}

static void deliver(const M68kRegisters *regs)
{
	pthread_mutex_lock(&mutex);
	const bool pending = host_pending;
	pthread_mutex_unlock(&mutex);
	/* A background application's scrap does not reach the others. */
	if (pending && is_front_process(regs))
		put_waiting_text(regs);
}

/* Called by patches/0004 from the guest's event loop. */
void BlueEmuClipboardHook(const M68kRegisters *regs)
{
	process_manager = true;
	deliver(regs);
}


/*
 *  SheepRazor's clipboard interface (clip.h)
 */

void ClipInit(void)
{
}

void ClipExit(void)
{
}

void ZeroScrap()
{
}

void PutScrap(uint32 type, void *scrap, int32 length)
{
	if (type != TEXT_TYPE || putting || length < 0)
		return;
	const std::string text((const char *)scrap,
		(uint32)length < MAX_TEXT ? (uint32)length : MAX_TEXT);

	pthread_mutex_lock(&mutex);
	/* The same text again is the Mac moving its scrap about. */
	if (text != guest_text) {
		guest_text = text;
		host_pending = false;		// the newer copy wins
		serial++;
	}
	pthread_mutex_unlock(&mutex);
}

/* Before the guest reads its scrap. */
void GetScrap(void **handle, uint32 type, int32 offset)
{
	if (type != TEXT_TYPE || putting || !process_manager)
		return;
	M68kRegisters regs;
	memset(&regs, 0, sizeof(regs));
	deliver(&regs);
}
