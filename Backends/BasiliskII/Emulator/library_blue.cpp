/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/* Running Basilisk II as a library: its thread, input and guest memory. */

#include "sysdeps.h"

#include <pthread.h>
#include <string.h>
#include <string>

#include "adb.h"
#include "cpu_emulation.h"

#include "blue.h"

extern int BlueEmuMain(int argc, char **argv);

static volatile int running = 0;
/* Held while guest memory is read from outside, and to take it away. */
static pthread_mutex_t memory = PTHREAD_MUTEX_INITIALIZER;
static bool gone = false;

static void *emulator(void *config)
{
	static char name[] = "BasiliskII", option[] = "--config", nogui[] = "--nogui", yes[] = "true";
	char *argv[] = { name, option, (char *)config, nogui, yes, NULL };

	BlueEmuMain(5, argv);
	running = 0;
	return NULL;
}

void BlueEmuExiting(void)
{
	pthread_mutex_lock(&memory);
	gone = true;
	pthread_mutex_unlock(&memory);
}

/* Where Basilisk II would end the process (see the patch to main_unix.cpp). */
void BlueEmuExited(int)
{
	running = 0;
	pthread_exit(NULL);
}

int BlueEmuStart(const char *vmdir)
{
	static bool started = false;
	pthread_t thread;
	pthread_attr_t attr;

	/* The emulator's globals allow one run per process. */
	if (started)
		return running;
	started = true;
	running = 1;
	pthread_attr_init(&attr);
	pthread_attr_setstacksize(&attr, 16 * 1024 * 1024);
	/* The folder's "prefs"; the PRAM is kept beside it. */
	const std::string config = std::string(vmdir) + "/prefs";
	if (pthread_create(&thread, &attr, emulator, strdup(config.c_str())) != 0)
		running = 0;
	else
		pthread_detach(thread);
	pthread_attr_destroy(&attr);
	return running;
}

int BlueEmuRunning(void) { return running; }

/* The ADB routines are safe once the emulator has set them up, which it has
   when it has published a frame. */
static bool ready(void)
{
	return running && !gone && BlueEmuSerial() != 0;
}

void BlueEmuMouseMove(int x, int y)
{
	if (ready())
		ADBMouseMoved(x, y);
}

void BlueEmuMouseButton(int down)
{
	if (!ready())
		return;
	if (down)
		ADBMouseDown(0);
	else
		ADBMouseUp(0);
}

void BlueEmuKey(int code, int down)
{
	if (!ready())
		return;
	if (down)
		ADBKeyDown(code);
	else
		ADBKeyUp(code);
}

/* RAM starts at 0, with the low memory globals in it. */
bool BlueGuestRead(uint32_t address, void *out, uint32_t length)
{
	if ((uint64)address + length > RAMSize)
		return false;
	Mac2Host_memcpy(out, address, length);
	return true;
}

/* The same, for Blue to read in place. */
int BlueEmuMemory(BlueEmuRange *out, int max)
{
	if (max < 1)
		return 0;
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
		ok = BlueGuestRead(address, out, length);
	pthread_mutex_unlock(&memory);
	return ok;
}
