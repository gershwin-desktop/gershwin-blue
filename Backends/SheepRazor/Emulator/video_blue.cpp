/*
 * Copyright (c) 2026 Simon Peter
 * Driver interface parts follow SheepShaver,
 * (C) 1997-2008 Christian Bauer and Marc Hellwig.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * SheepRazor's video driver for running inside Blue: no SDL and no window
 * of its own.  The guest draws into a frame buffer, and about 30 times a
 * second the whole screen and each guest window are published for Blue to
 * show (BlueEmu.h).  Window tracking is SheepRazor's seamless mode core.
 */

#include "sysdeps.h"

#include <pthread.h>
#include <string.h>
#include <stdio.h>
#include <map>
#include <vector>

#include "adb.h"
#include "cpu_emulation.h"
#include "main.h"
#include "prefs.h"
#include "seamless.h"
#include "../seamless/seamless_pieces.h"
#include "video.h"
#include "video_defs.h"
#include "vm_alloc.h"

#include "BlueEmu.h"

extern int BlueEmuMain(int argc, char **argv);

static uint8 *frameBuffer = NULL;
static uint32 frameBufferSize = 0;
static int screenWidth = 1024, screenHeight = 768;

/* What has been published; guarded by the mutex. */
struct PublishedWindow
{
  BlueEmuWindow info;
  std::vector<uint32_t> pixels;
  int w, h;
  uint32_t version;
};
static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static std::vector<uint32_t> shownScreen;
static std::vector<BlueEmuWindow> shownWindows;
static std::map<uint32, PublishedWindow> shownPieces;
static volatile uint32 serial = 0;
static volatile int running = 0;

/* Only the emulation thread uses these. */
static std::vector<uint32_t> canvas;
static std::map<uint32, seamless::Piece> pieces;


/*
 *  The driver
 */

bool VideoInit(void)
{
	const char *mode = PrefsFindString("screen");
	if (mode != NULL)
		sscanf(mode, "win/%d/%d", &screenWidth, &screenHeight);

	VideoInfo *p = VModes;
	for (int depth = APPLE_1_BIT; depth <= APPLE_32_BIT; depth++, p++) {
		p->viType = DIS_WINDOW;
		p->viXsize = screenWidth;
		p->viYsize = screenHeight;
		p->viRowBytes = TrivialBytesPerRow(screenWidth, depth);
		p->viAppleMode = depth;
		p->viAppleID = APPLE_CUSTOM;
	}
	memset(p, 0, sizeof(*p));
	p->viType = DIS_INVALID;
	cur_mode = APPLE_32_BIT - APPLE_1_BIT;
	display_type = DIS_WINDOW;

	frameBufferSize = (screenHeight + 2) * screenWidth * 4;
	frameBuffer = (uint8 *)vm_acquire(frameBufferSize, VM_MAP_DEFAULT | VM_MAP_32BIT);
	if (frameBuffer == VM_MAP_FAILED)
		return false;
	screen_base = Host2MacAddr(frameBuffer);

	private_data = NULL;
	video_activated = true;
	video_cursor_caps = VIDEO_CURSOR_COLOR;
	canvas.assign((size_t)screenWidth * screenHeight, 0xff000000);
	seamless::SetPerWindow(true);
	ADBSetRelMouseMode(false);
	return true;
}

void VideoExit(void)
{
	if (frameBuffer != NULL) {
		vm_release(frameBuffer, frameBufferSize);
		frameBuffer = NULL;
	}
}

int16 video_mode_change(VidLocals *csSave, uint32 ParamPtr)
{
	for (int i = 0; VModes[i].viType != DIS_INVALID; i++) {
		if (ReadMacInt16(ParamPtr + csMode) == VModes[i].viAppleMode
		    && ReadMacInt32(ParamPtr + csData) == VModes[i].viAppleID) {
			cur_mode = i;
			memset(frameBuffer, 0, frameBufferSize);
			WriteMacInt32(ParamPtr + csBaseAddr, screen_base);
			csSave->saveBaseAddr = screen_base;
			csSave->saveData = VModes[i].viAppleID;
			csSave->saveMode = VModes[i].viAppleMode;
			csSave->savePage = ReadMacInt16(ParamPtr + csPage);
			return noErr;
		}
	}
	return paramErr;
}

/* The whole screen is read every frame, so there is nothing to note. */
void video_set_dirty_area(int, int, int, int) {}
void video_set_palette(void) {}
void video_set_gamma(int) {}

/* Saying yes keeps QuickDraw from drawing the pointer into the frame, where
   it would stick to the windows; the host's own pointer is what shows. */
bool video_can_change_cursor(void) { return true; }
/* Written by the emulation thread, read by BlueEmuCursorImage(). */
static BlueEmuCursor cursor;

void video_set_cursor(void)
{
	pthread_mutex_lock(&mutex);
	const bool shown = MacCursorImage.width > 0 && MacCursorImage.width <= 32
		&& MacCursorImage.height <= 32;
	cursor.serial++;
	cursor.w = shown ? MacCursorImage.width : 0;
	cursor.h = shown ? MacCursorImage.height : 0;
	cursor.hotX = MacCursorImage.hot_x;
	cursor.hotY = MacCursorImage.hot_y;
	if (shown)
		memcpy(cursor.argb, MacCursorImage.argb, (size_t)cursor.w * cursor.h * 4);
	pthread_mutex_unlock(&mutex);
}

int BlueEmuCursorImage(BlueEmuCursor *out)
{
	pthread_mutex_lock(&mutex);
	*out = cursor;
	pthread_mutex_unlock(&mutex);
	return out->serial != 0;
}


/*
 *  Publishing
 */

static void convert_screen(void)
{
	const VideoInfo &m = VModes[cur_mode];
	const uint8 *src = frameBuffer;

	for (int y = 0; y < screenHeight; y++, src += m.viRowBytes) {
		uint32_t *dst = &canvas[(size_t)y * screenWidth];
		switch (m.viAppleMode) {
		case APPLE_32_BIT:
			for (int x = 0; x < screenWidth; x++)
				dst[x] = 0xff000000 | (src[x * 4 + 1] << 16) | (src[x * 4 + 2] << 8) | src[x * 4 + 3];
			break;
		case APPLE_16_BIT:
			for (int x = 0; x < screenWidth; x++) {
				const unsigned v = (src[x * 2] << 8) | src[x * 2 + 1];
				const unsigned r = (v >> 10) & 31, g = (v >> 5) & 31, b = v & 31;
				dst[x] = 0xff000000 | (((r << 3) | (r >> 2)) << 16)
					| (((g << 3) | (g >> 2)) << 8) | ((b << 3) | (b >> 2));
			}
			break;
		default: {
			const int bits = 1 << (m.viAppleMode - APPLE_1_BIT);
			for (int x = 0; x < screenWidth; x++) {
				const int shift = 8 - bits - (x * bits) % 8;
				const rgb_color &c = mac_pal[(src[x * bits / 8] >> shift) & ((1 << bits) - 1)];
				dst[x] = 0xff000000 | (c.red << 16) | (c.green << 8) | c.blue;
			}
			break;
		}
		}
	}
}

static void publish(void)
{
	static uint32 tick = 0;
	const int pitch = screenWidth * 4;

	tick++;
	convert_screen();
	seamless::Update(screenWidth, screenHeight, (const uint8 *)&canvas[0], pitch, NULL);

	const std::vector<seamless::Window> &windows = seamless::Windows();
	const seamless::Display display = { 0, 0, screenWidth, screenHeight, 0, 0 };
	const seamless::FrameView frame = { (const uint8 *)&canvas[0], pitch,
		screenWidth, screenHeight, false, NULL, seamless::OwnerMap() };
	std::vector<BlueEmuWindow> list;
	std::map<uint32, seamless::Piece> kept;

	for (size_t i = 0; i < windows.size(); i++) {
		const seamless::Window &g = windows[i];
		int x, y, w, h;
		if (!seamless::VisiblePart(g, display, x, y, w, h))
			continue;
		seamless::Piece &piece = kept[g.addr];
		if (pieces.count(g.addr))
			piece = pieces[g.addr];
		piece.x = x;
		piece.y = y;
		piece.w = w;
		piece.h = h;
		piece.id = i + 1;
		seamless::PieceResize(piece);
		seamless::PieceRefreshAll(piece, frame, g.region, tick);

		BlueEmuWindow info = {};
		info.address = g.addr;
		info.layer = g.app_layer;
		info.x = x;
		info.y = y;
		info.w = w;
		info.h = h;
		info.contentTop = g.content_top;
		info.hilited = g.hilited;
		info.floating = g.floating;
		snprintf(info.title, sizeof(info.title), "%s", g.title.c_str());
		list.push_back(info);
	}
	pieces.swap(kept);

	pthread_mutex_lock(&mutex);
	shownScreen = canvas;
	shownWindows = list;
	std::map<uint32, PublishedWindow> next;
	for (size_t i = 0; i < list.size(); i++) {
		const seamless::Piece &piece = pieces[list[i].address];
		PublishedWindow &out = next[list[i].address];
		if (shownPieces.count(list[i].address))
			out = shownPieces[list[i].address];
		std::vector<uint32_t> now((size_t)piece.w * piece.h);
		for (int row = 0; row < piece.h; row++)
			memcpy(&now[(size_t)row * piece.w], &piece.pix[(size_t)row * piece.pix_w], piece.w * 4);
		if (now != out.pixels || out.w != piece.w) {
			out.pixels.swap(now);
			out.w = piece.w;
			out.h = piece.h;
			out.version++;
		}
		out.info = list[i];
	}
	shownPieces.swap(next);
	serial++;
	pthread_mutex_unlock(&mutex);
}

void VideoVBL(void)
{
	static bool odd = false;

	if (private_data != NULL && private_data->interruptsEnabled)
		VSLDoInterruptService(private_data->vslServiceID);
	odd = !odd;
	if (odd && frameBuffer != NULL)
		publish();
}


/*
 *  The interface to Blue
 */

static void *emulator(void *vmdir)
{
	static char name[] = "SheepRazor", nogui[] = "--nogui", yes[] = "true";
	char *argv[] = { name, nogui, yes, (char *)vmdir, NULL };

	BlueEmuMain(4, argv);
	running = 0;
	return NULL;
}

/* Where SheepRazor would end the process (see the patch to main_unix.cpp). */
void BlueEmuExited(int)
{
	running = 0;
	pthread_exit(NULL);
}

int BlueEmuStart(const char *vmdir)
{
	pthread_t thread;
	pthread_attr_t attr;

	if (running)
		return 1;
	running = 1;
	pthread_attr_init(&attr);
	pthread_attr_setstacksize(&attr, 16 * 1024 * 1024);
	if (pthread_create(&thread, &attr, emulator, strdup(vmdir)) != 0)
		running = 0;
	else
		pthread_detach(thread);
	pthread_attr_destroy(&attr);
	return running;
}

int BlueEmuRunning(void) { return running; }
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
	std::map<uint32, PublishedWindow>::iterator it = shownPieces.find(address);

	if (it == shownPieces.end() || it->second.pixels.empty())
		return NULL;
	*w = it->second.w;
	*h = it->second.h;
	*version = it->second.version;
	return &it->second.pixels[0];
}

void BlueEmuMouseMove(int x, int y)
{
	if (running)
		ADBMouseMoved(x, y);
}

void BlueEmuMouseButton(int down)
{
	if (!running)
		return;
	if (down)
		ADBMouseDown(0);
	else
		ADBMouseUp(0);
}

void BlueEmuKey(int code, int down)
{
	if (!running)
		return;
	if (down)
		ADBKeyDown(code);
	else
		ADBKeyUp(code);
}

void BlueEmuSelectWindow(uint32_t address, uint32_t layer)
{
	if (running)
		seamless::RequestSelect(address, layer);
}

/* Low memory and RAM, as BlueEmuPeek allows. */
int BlueEmuMemory(BlueEmuRange *out, int max)
{
	if (max < 2)
		return 0;
	out[0] = { 0, 0x3000, Mac2HostAddr(0) };
	out[1] = { (uint32_t)RAMBase, (uint32_t)RAMSize, Mac2HostAddr(RAMBase) };
	return 2;
}

int BlueEmuPeek(uint32_t address, void *out, uint32_t length)
{
	const uint64 end = (uint64)address + length;

	if (!running || serial == 0
	    || !(end <= 0x3000 || (address >= RAMBase && end <= (uint64)RAMBase + RAMSize)))
		return 0;
	Mac2Host_memcpy(out, address, length);
	return 1;
}
