/*
 * Copyright (c) 2026 Simon Peter
 * Driver interface parts follow SheepShaver,
 * (C) 1997-2008 Christian Bauer and Marc Hellwig.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * The emulator's sound output, on ALSA's "default" device, which is the
 * sound server's where one runs.
 *
 * A thread asks the guest for a block of samples through an interrupt and
 * writes it to the device, which sets the pace.  The guest's volume and mute
 * settings are applied to the samples; the host's mixer is left alone.  The
 * device runs only while the guest has a sound source.
 */

#include "sysdeps.h"

#include <alsa/asoundlib.h>
#include <pthread.h>
#include <time.h>
#include <unistd.h>

#include "cpu_emulation.h"
#include "main.h"
#include "prefs.h"
#include "audio.h"
#include "audio_defs.h"

#define DEBUG 0
#include "debug.h"

/* The one format offered: the guest's mixer converts everything to it. */
static const unsigned int Rate = 44100;
static const int Channels = 2;
static const int BlockFrames = 1024;
static const snd_pcm_uframes_t BufferFrames = 6 * BlockFrames;
/* What is queued before the device starts, at first and again after it has
   run dry.  A device starts with the first frames by default, and the guest
   gives its blocks little faster than they are played: it then runs dry
   between every two, which is heard as choppy sound. */
static const snd_pcm_uframes_t StartFrames = 4 * BlockFrames;

/* Silence written after the last sound before the device is stopped: more
   than the device holds.  A stopped JACK client goes on playing its last
   period, heard as a buzz if any sound is left in it. */
static int tailFrames = 0;

static snd_pcm_t *pcm = NULL;
static pthread_t thread;
static bool threadRunning = false;
static volatile bool quit = false;

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t blockReady = PTHREAD_COND_INITIALIZER;
static bool filled = false;               /* AudioInterrupt() has filled block */
static volatile bool blockWanted = false;
static int16 block[BlockFrames * Channels];
static int blockLength = 0;               /* frames in block */

/* 8.8 fixed point, left in the upper half; 0x0100 is full volume. */
static volatile uint32 mainVolume = 0x01000100, speakerVolume = 0x01000100;
static volatile bool mainMute = false, speakerMute = false;


static int64_t now_usec(void)
{
	struct timespec t;

	clock_gettime(CLOCK_MONOTONIC, &t);
	return (int64_t)t.tv_sec * 1000000 + t.tv_nsec / 1000;
}

static bool open_device(bool complain)
{
	int err = snd_pcm_open(&pcm, "default", SND_PCM_STREAM_PLAYBACK,
	                       SND_PCM_NONBLOCK);
	if (err >= 0) {
		snd_pcm_hw_params_t *hw;
		snd_pcm_hw_params_alloca(&hw);
		unsigned int rate = Rate;
		snd_pcm_uframes_t period = BlockFrames, buffer = BufferFrames;

		if ((err = snd_pcm_hw_params_any(pcm, hw)) >= 0
		    && (err = snd_pcm_hw_params_set_access(pcm, hw, SND_PCM_ACCESS_RW_INTERLEAVED)) >= 0
		    && (err = snd_pcm_hw_params_set_format(pcm, hw, SND_PCM_FORMAT_S16)) >= 0
		    && (err = snd_pcm_hw_params_set_channels(pcm, hw, Channels)) >= 0
		    && (err = snd_pcm_hw_params_set_rate_near(pcm, hw, &rate, NULL)) >= 0
		    && (err = snd_pcm_hw_params_set_period_size_near(pcm, hw, &period, NULL)) >= 0
		    && (err = snd_pcm_hw_params_set_buffer_size_near(pcm, hw, &buffer)) >= 0
		    && (err = snd_pcm_hw_params(pcm, hw)) >= 0
		    && rate != Rate)
			err = -EINVAL;
		if (err >= 0)
			err = snd_pcm_hw_params_get_period_size(hw, &period, NULL);
		if (err >= 0)
			err = snd_pcm_hw_params_get_buffer_size(hw, &buffer);
		if (err >= 0) {
			/* The device may have given less room than was asked. */
			snd_pcm_uframes_t start = StartFrames;
			snd_pcm_sw_params_t *sw;

			if (start + period > buffer)
				start = buffer > period ? buffer - period : 1;
			snd_pcm_sw_params_alloca(&sw);
			if ((err = snd_pcm_sw_params_current(pcm, sw)) >= 0
			    && (err = snd_pcm_sw_params_set_start_threshold(pcm, sw, start)) >= 0)
				err = snd_pcm_sw_params(pcm, sw);
		}
		if (err >= 0) {
			tailFrames = buffer + 2 * BlockFrames;
			fprintf(stderr, "Audio: period %lu, buffer %lu frames\n",
			        (unsigned long)period, (unsigned long)buffer);
			return true;
		}
		snd_pcm_close(pcm);
		pcm = NULL;
	}
	if (complain)
		fprintf(stderr, "Audio: cannot use the ALSA device \"default\": %s\n",
		        snd_strerror(err));
	return false;
}

/* The guest's volume settings, applied to the samples in block. */
static void apply_volume(int frames)
{
	const uint32 m = mainVolume, s = speakerVolume;
	const bool mute = mainMute || speakerMute;

	for (int c = 0; c < Channels; c++) {
		const int shift = c == 0 ? 16 : 0;
		uint32 a = (m >> shift) & 0xffff, b = (s >> shift) & 0xffff;
		const int32 gain = mute ? 0
			: (int32)((a < 0x100 ? a : 0x100) * (b < 0x100 ? b : 0x100));

		if (gain == 0x10000)
			continue;
		for (int i = c; i < frames * Channels; i += Channels)
			block[i] = (int16)(((int64_t)block[i] * gain) >> 16);
	}
}

/* Writes all of block; false when the device does not take it. */
static bool play(int frames)
{
	const int16 *p = block;
	const int64_t giveUp = now_usec() + 1000000;

	while (frames > 0 && !quit) {
		snd_pcm_sframes_t n = snd_pcm_writei(pcm, p, frames);

		if (n >= 0) {
			p += n * Channels;
			frames -= n;
		} else if (n != -EAGAIN) {
			/* Told in the log, more rarely the longer it goes on. */
			static unsigned long dry;
			if (n == -EPIPE && (++dry & (dry - 1)) == 0)
				fprintf(stderr, "Audio: the device ran dry (%lu times)\n", dry);
			if (snd_pcm_recover(pcm, n, 1) < 0)
				return false;
		}
		if (frames > 0) {
			if (now_usec() > giveUp)
				return false;
			if (snd_pcm_wait(pcm, 100) < 0)
				usleep(10000);
		}
	}
	return true;
}

/* Has the guest fill block; returns the number of frames it gave. */
static int fetch(void)
{
	pthread_mutex_lock(&lock);
	filled = false;
	blockWanted = true;
	pthread_mutex_unlock(&lock);
	SetInterruptFlag(INTFLAG_AUDIO);
	TriggerInterrupt();

	/* The answer can take long: a paused or starting guest takes no
	   interrupts. */
	int frames = 0;
	pthread_mutex_lock(&lock);
	while (!quit && !filled) {
		struct timespec until;

		clock_gettime(CLOCK_REALTIME, &until);
		until.tv_nsec += 100000000;
		if (until.tv_nsec >= 1000000000) {
			until.tv_nsec -= 1000000000;
			until.tv_sec++;
		}
		pthread_cond_timedwait(&blockReady, &lock, &until);
	}
	if (filled)
		frames = blockLength;
	pthread_mutex_unlock(&lock);
	return frames;
}

static void *stream(void *)
{
	bool running = false;
	int tail = 0;           /* silent frames still to write once idle */
	int64_t played = 0;     /* when the device will have played everything */
	int64_t retry = 0;      /* when to try a lost device again */

	while (!quit) {
		const bool active = __atomic_load_n(&AudioStatus.num_sources, __ATOMIC_RELAXED) > 0;
		int frames = 0;

		if (active) {
			if (!running) {
				if (pcm != NULL)
					snd_pcm_prepare(pcm);
				running = true;
				played = now_usec();
			}
			frames = fetch();
			tail = tailFrames;
		} else if (tail <= 0) {
			if (running && pcm != NULL)
				snd_pcm_drop(pcm);
			running = false;
			usleep(10000);
			continue;
		}

		if (frames == 0) {
			memset(block, 0, sizeof(block));
			frames = BlockFrames;
			if (!active)
				tail -= frames;
		} else
			apply_volume(frames);

		/* A device can go away, as when the sound server restarts.  The
		   guest's sounds go on meanwhile, unheard, at their own pace. */
		if (pcm == NULL && now_usec() >= retry && !open_device(false))
			retry = now_usec() + 2000000;
		if (pcm != NULL && !play(frames)) {
			snd_pcm_close(pcm);
			pcm = NULL;
			retry = now_usec() + 2000000;
		}

		/* A device that takes samples faster than it could play them, as
		   ALSA's "null" does, must not make the guest race through them. */
		const int64_t now = now_usec();
		if (played < now)
			played = now;
		played += (int64_t)frames * 1000000 / Rate;
		const int64_t ahead = played - now
			- (int64_t)(BufferFrames + 2 * BlockFrames) * 1000000 / Rate;
		if (ahead > 0)
			usleep(ahead);
	}
	return NULL;
}


void AudioInit(void)
{
	AudioStatus.sample_rate = Rate << 16;
	AudioStatus.sample_size = 16;
	AudioStatus.channels = Channels;
	AudioStatus.mixer = 0;
	AudioStatus.num_sources = 0;
	audio_component_flags = cmpWantsRegisterMessage | kStereoOut | k16BitOut;
	audio_frames_per_block = BlockFrames;

	audio_sample_rates.push_back(Rate << 16);
	audio_sample_sizes.push_back(16);
	audio_channel_counts.push_back(Channels);

	audio_open = false;
	if (PrefsFindBool("nosound") || !open_device(true))
		return;

	quit = false;
	threadRunning = pthread_create(&thread, NULL, stream, NULL) == 0;
	if (!threadRunning) {
		snd_pcm_close(pcm);
		pcm = NULL;
		return;
	}
	audio_open = true;
}

void AudioExit(void)
{
	if (threadRunning) {
		quit = true;
		pthread_join(thread, NULL);
		threadRunning = false;
	}
	if (pcm != NULL) {
		snd_pcm_close(pcm);
		pcm = NULL;
	}
	audio_open = false;
}

/* The thread follows AudioStatus.num_sources itself. */
void audio_enter_stream(void) {}
void audio_exit_stream(void) {}

/* In the emulator's thread: the guest's mixer hands over the next block. */
void AudioInterrupt(void)
{
	D(bug("AudioInterrupt\n"));
	if (!blockWanted)
		return;
	blockWanted = false;
	blockLength = 0;

	if (AudioStatus.mixer && audio_data) {
		M68kRegisters r;

		r.a[0] = audio_data + adatStreamInfo;
		r.a[1] = AudioStatus.mixer;
		Execute68k(audio_data + adatGetSourceData, &r);

		const uint32 info = ReadMacInt32(audio_data + adatStreamInfo);
		if (info) {
			uint32 frames = ReadMacInt32(info + scd_sampleCount);
			const uint32 buffer = ReadMacInt32(info + scd_buffer);

			if (frames > (uint32)BlockFrames)
				frames = BlockFrames;
			if (buffer) {
				for (uint32 i = 0; i < frames * Channels; i++)
					block[i] = (int16)ReadMacInt16(buffer + i * 2);
				blockLength = frames;
			}
		}
	}
	pthread_mutex_lock(&lock);
	filled = true;
	pthread_cond_signal(&blockReady);
	pthread_mutex_unlock(&lock);
}

/* Only the one format is offered. */
bool audio_set_sample_rate(int index) { return index == 0; }
bool audio_set_sample_size(int index) { return index == 0; }
bool audio_set_channels(int index) { return index == 0; }

bool audio_get_main_mute(void) { return mainMute; }
uint32 audio_get_main_volume(void) { return mainVolume; }
bool audio_get_speaker_mute(void) { return speakerMute; }
uint32 audio_get_speaker_volume(void) { return speakerVolume; }
void audio_set_main_mute(bool mute) { mainMute = mute; }
void audio_set_main_volume(uint32 vol) { mainVolume = vol; }
void audio_set_speaker_mute(bool mute) { speakerMute = mute; }
void audio_set_speaker_volume(uint32 vol) { speakerVolume = vol; }
