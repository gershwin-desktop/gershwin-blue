/*
 * Copyright (c) 2026 Simon Peter
 * Driver interface parts follow Basilisk II,
 * (C) 1997-2008 Christian Bauer.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * Basilisk II's video driver for running inside Blue: no window of its own.
 * The guest draws into a frame buffer, and about 30 times a second the whole
 * screen and each guest window are published for Blue to show (BlueEmu.h).
 */

#include "sysdeps.h"

#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <X11/Xlib.h>
#include <map>
#include <vector>

#include "cpu_emulation.h"
#include "main.h"
#include "adb.h"
#include "prefs.h"
#include "video.h"
#include "video_defs.h"

#include "blue.h"

/* main_unix.cpp expects the X11 video driver to have these. */
Display *x_display = NULL;
char *x_display_name = NULL;

static int screenWidth = 1024, screenHeight = 768;
static uint8 *frameBuffer = NULL;
static size_t frameBufferSize = 0;
static uint8 clut[256 * 3];
static volatile bool shown = false;     /* the driver is open */

/* What has been published; guarded by the mutex. */
struct PublishedWindow
{
	BlueWindowPicture picture;
	uint32_t version;
};
static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static std::vector<uint32_t> shownScreen;
static std::vector<BlueEmuWindow> shownWindows;
static std::map<uint32_t, PublishedWindow> shownPictures;
static volatile uint32_t serial = 0;

/* Only the emulation thread uses this. */
static std::vector<uint32_t> canvas;


class Blue_monitor : public monitor_desc {
public:
	Blue_monitor(const vector<video_mode> &modes, video_depth depth, uint32 id)
		: monitor_desc(modes, depth, id) {}
	virtual void switch_to_current_mode(void)
	{
		memset(frameBuffer, 0, frameBufferSize);
		set_mac_frame_base(Host2MacAddr(frameBuffer));
	}
	virtual void set_palette(uint8 *pal, int num)
	{
		memcpy(clut, pal, (num > 256 ? 256 : num) * 3);
	}
	virtual void set_gamma(uint8 *, int) {}
};

/* The Mac addresses memory from the start of its RAM upwards, so the frame
   buffer has to lie above that. */
static uint8 *frame_memory(size_t size)
{
#ifdef BLUE_MACPHOENIX
	/* MacPhoenix maps only its own block for the processor, with 8 MB for
	   the screen behind the ROM and the scratch memory. */
	return size <= 0x800000 ? ROMBaseHost + ROMSize + 0x10000 : NULL;
#endif
	for (uintptr away = 0x20000000; away < 0xc0000000; away += 0x10000000) {
		void *p = mmap((void *)(MEMBaseDiff + away), size, PROT_READ | PROT_WRITE,
		               MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
		if (p == MAP_FAILED)
			continue;
		if ((uintptr)p >= MEMBaseDiff && (uintptr)p + size - MEMBaseDiff <= 0xf0000000)
			return (uint8 *)p;
		munmap(p, size);
	}
	return NULL;
}

bool VideoInit(bool)
{
	const char *mode = PrefsFindString("screen");
	/* A third number limits the colours, in bits per pixel. */
	int bits = 32;
	if (mode != NULL)
		sscanf(mode, "win/%d/%d/%d", &screenWidth, &screenHeight, &bits);
#ifdef BLUE_MACPHOENIX
	/* A screen too large for the room in millions gets fewer colours. */
	while (bits > 8
	       && (size_t)(screenHeight + 2) * screenWidth * (bits > 16 ? 4 : 2) > 0x800000)
		bits /= 2;
#endif
	const int deepest = bits <= 8 ? VDEPTH_8BIT
		: bits <= 16 ? VDEPTH_16BIT : VDEPTH_32BIT;

	vector<video_mode> modes;
	for (int depth = VDEPTH_1BIT; depth <= deepest; depth++) {
		video_mode m;
		m.x = screenWidth;
		m.y = screenHeight;
		m.resolution_id = 0x80;
		m.depth = (video_depth)depth;
		m.bytes_per_row = TrivialBytesPerRow(screenWidth, (video_depth)depth);
		m.user_data = 0;
		modes.push_back(m);
	}
	frameBufferSize = (size_t)(screenHeight + 2) * screenWidth * 4;
#ifdef BLUE_MACPHOENIX
	if (frameBufferSize > 0x800000)
		frameBufferSize = 0x800000;
#endif
	frameBuffer = frame_memory(frameBufferSize);
	if (frameBuffer == NULL)
		return false;

	Blue_monitor *monitor = new Blue_monitor(modes, (video_depth)deepest, 0x80);
	monitor->set_mac_frame_base(Host2MacAddr(frameBuffer));
	VideoMonitors.push_back(monitor);
	canvas.assign((size_t)screenWidth * screenHeight, 0xff000000);
	ADBSetRelMouseMode(false);
	shown = true;
	return true;
}

void VideoExit(void)
{
	shown = false;
	VideoMonitors.clear();
	if (frameBuffer != NULL) {
#ifndef BLUE_MACPHOENIX
		munmap(frameBuffer, frameBufferSize);
#endif
		frameBuffer = NULL;
	}
}

void VideoQuitFullScreen(void) {}
void VideoRefresh(void) {}


/*
 *  Publishing
 */

static void convert_screen(const video_mode &m)
{
	const uint8 *src = frameBuffer;

	for (int y = 0; y < screenHeight; y++, src += m.bytes_per_row) {
		uint32_t *dst = &canvas[(size_t)y * screenWidth];

		switch (m.depth) {
		case VDEPTH_32BIT:
			for (int x = 0; x < screenWidth; x++)
				dst[x] = 0xff000000 | (src[x * 4 + 1] << 16) | (src[x * 4 + 2] << 8) | src[x * 4 + 3];
			break;
		case VDEPTH_16BIT:
			for (int x = 0; x < screenWidth; x++) {
				const unsigned v = (src[x * 2] << 8) | src[x * 2 + 1];
				const unsigned r = (v >> 10) & 31, g = (v >> 5) & 31, b = v & 31;
				dst[x] = 0xff000000 | (((r << 3) | (r >> 2)) << 16)
					| (((g << 3) | (g >> 2)) << 8) | ((b << 3) | (b >> 2));
			}
			break;
		default: {
			const int bits = 1 << (m.depth - VDEPTH_1BIT);
			for (int x = 0; x < screenWidth; x++) {
				const int shift = 8 - bits - (x * bits) % 8;
				const uint8 *c = &clut[3 * ((src[x * bits / 8] >> shift) & ((1 << bits) - 1))];
				dst[x] = 0xff000000 | (c[0] << 16) | (c[1] << 8) | c[2];
			}
			break;
		}
		}
	}
}

static void publish(const video_mode &mode)
{
	std::vector<BlueWindowPicture> pictures;

	convert_screen(mode);
	BlueWindowsRead(&canvas[0], screenWidth, screenHeight, pictures);

	pthread_mutex_lock(&mutex);
	shownScreen = canvas;
	shownWindows.clear();
	std::map<uint32_t, PublishedWindow> next;
	for (size_t i = 0; i < pictures.size(); i++) {
		BlueWindowPicture &p = pictures[i];
		PublishedWindow &out = next[p.info.address];
		const std::map<uint32_t, PublishedWindow>::iterator was = shownPictures.find(p.info.address);

		if (was != shownPictures.end())
			out = was->second;
		if (p.w != out.picture.w || p.pixels != out.picture.pixels) {
			out.picture.pixels.swap(p.pixels);
			out.picture.w = p.w;
			out.picture.h = p.h;
			out.version++;
		}
		out.picture.info = p.info;
		shownWindows.push_back(p.info);
	}
	shownPictures.swap(next);
	serial++;
	pthread_mutex_unlock(&mutex);
}

void VideoInterrupt(void)
{
	static bool odd = false;

	odd = !odd;
	if (odd && shown && !VideoMonitors.empty())
		publish(VideoMonitors[0]->get_current_mode());
}


/*
 *  The interface to Blue
 */

uint32_t BlueEmuSerial(void) { return serial; }
void BlueEmuLock(void) { pthread_mutex_lock(&mutex); }
void BlueEmuUnlock(void) { pthread_mutex_unlock(&mutex); }

const uint32_t *BlueEmuScreen(int *width, int *height)
{
	if (shownScreen.empty())
		return NULL;
	*width = screenWidth;
	*height = screenHeight;
	return &shownScreen[0];
}

int BlueEmuWindows(BlueEmuWindow *out, int max)
{
	const int n = (int)shownWindows.size() < max ? (int)shownWindows.size() : max;

	for (int i = 0; i < n; i++)
		out[i] = shownWindows[i];
	return n;
}

const uint32_t *BlueEmuWindowPixels(uint32_t address, int *w, int *h, uint32_t *version)
{
	std::map<uint32_t, PublishedWindow>::iterator it = shownPictures.find(address);

	if (it == shownPictures.end() || it->second.picture.pixels.empty())
		return NULL;
	*w = it->second.picture.w;
	*h = it->second.picture.h;
	*version = it->second.version;
	return &it->second.picture.pixels[0];
}
