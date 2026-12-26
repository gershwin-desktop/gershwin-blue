/*
 * Copyright (c) 2026 Simon Peter
 * Driver interface parts follow Basilisk II,
 * (C) 1997-2008 Christian Bauer.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * The text clipboard between Blue and the guest.
 *
 * Guest to host: Basilisk II's patch of PutScrap() calls in here, and the
 * 'TEXT' flavour is kept for BlueEmuClipboard().
 *
 * Host to guest: BlueEmuSetClipboard() only notes the text; guest_blue.cpp
 * puts it on the guest's scrap when the Scrap Manager may be called.  Text is
 * MacRoman with CR line ends on both sides of this file.
 */

#include "sysdeps.h"

#include <pthread.h>
#include <string.h>
#include <string>

#include "clip.h"

#include "blue.h"

#define TEXT_TYPE (((uint32)'T' << 24) | ('E' << 16) | ('X' << 8) | 'T')
static const uint32 MAX_TEXT = 256 * 1024;

/* Guarded by the mutex. */
static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static std::string guest_text;		// what the guest's scrap last held
static std::string host_text;		// waiting to go to the guest
static volatile bool host_pending = false;
static uint32_t serial = 0;

static bool putting = false;		// PutScrap() is being called by us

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

bool BlueClipboardWaiting(void)
{
	return host_pending;
}

bool BlueClipboardTake(std::string &text)
{
	pthread_mutex_lock(&mutex);
	const bool pending = host_pending;
	if (pending) {
		text = host_text;
		host_pending = false;
		guest_text = host_text;		// so that it is not taken for a guest copy
	}
	pthread_mutex_unlock(&mutex);
	return pending;
}

void BlueClipboardPutting(bool on)
{
	putting = on;
}


/*
 *  Basilisk II's clipboard interface (clip.h)
 */

void ClipInit(void) {}
void ClipExit(void) {}
void ZeroScrap() {}
void GetScrap(void **, uint32, int32) {}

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
