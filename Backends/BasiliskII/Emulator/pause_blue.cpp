/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * Suspending the guest.  The emulation thread waits at its next 60 Hz
 * interrupt (patches/0003), where it holds no lock, and the interrupts are
 * held back meanwhile, so nothing runs and none pile up.
 */

#include "sysdeps.h"

#include <pthread.h>

#include "main.h"

#include "blue.h"

extern bool tick_inhibit;			// main_unix.cpp

static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t resumed = PTHREAD_COND_INITIALIZER;
static volatile bool paused = false;

void BlueEmuSetPaused(int pause)
{
	pthread_mutex_lock(&mutex);
	paused = pause != 0;
	if (!paused)
		pthread_cond_broadcast(&resumed);
	pthread_mutex_unlock(&mutex);
}

/* On the emulation thread. */
void BlueEmuPausePoint(void)
{
	if (!paused)
		return;
	pthread_mutex_lock(&mutex);
	if (paused) {
		tick_inhibit = true;
		while (paused)
			pthread_cond_wait(&resumed, &mutex);
		tick_inhibit = false;
	}
	pthread_mutex_unlock(&mutex);
}
