/*
 * Copyright (c) 2026 Simon Peter
 * Driver interface parts follow SheepShaver,
 * (C) 1997-2008 Christian Bauer and Marc Hellwig.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * The clipboard between Blue and the guest: text, its styles and pictures.
 *
 * Guest to host: the ROM's ZeroScrap() and PutScrap() are patched to call in
 * here, which notes what is copied.  The next time the front application
 * fetches an event, when the Toolbox may be called, it is made ready for
 * BlueEmuScrap(): the fonts are given their names, and a picture is drawn by
 * QuickDraw into an offscreen world, so that every kind of PICT comes out.
 *
 * Host to guest: BlueEmuSetScrap() only notes the items.  They are put on the
 * guest's scrap the next time the front application fetches an event
 * (patches/0004), or asks for the scrap itself.  Text is MacRoman with CR
 * line ends on both sides of this file.
 */

#include "sysdeps.h"

#include <pthread.h>
#include <string.h>
#include <map>
#include <string>
#include <vector>

#include "clip.h"
#include "cpu_emulation.h"
#include "emul_op.h"
#include "macos_util.h"
#include "main.h"
#include "thunks.h"

#include "BlueEmu.h"

#define TEXT_TYPE FOURCC('T','E','X','T')
#define STYL_TYPE FOURCC('s','t','y','l')
#define PICT_TYPE FOURCC('P','I','C','T')
static const uint32 MAX_TEXT = 256 * 1024;
static const uint32 MAX_PICT = 16 * 1024 * 1024;
/* What the usual program has memory to paste. */
static const uint32 ANY_PICT = 384 * 1024;
/* The longer side of the offscreen world a picture is drawn in. */
static const int MAX_SIDE = 2048;

typedef std::map<uint32, std::string> Scrap;
typedef std::vector<std::string> Pictures;

extern void BlueEmuLinksHook(const M68kRegisters *regs);	// links_blue.cpp

/* Guarded by the mutex. */
static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static std::string published;		// the guest's last copy, as items
static std::string published_text;
static std::string host_items;		// waiting to go to the guest
static bool host_pending = false;
static uint32_t serial = 0;

/* Only the emulation thread uses these. */
static Scrap copied;				// since the last ZeroScrap()
static Scrap held;					// what the guest's scrap is known to hold
static bool held_from_host = false;
static bool dirty = false;			// "copied" has not been looked at
static bool putting = false;		// PutScrap() is being called by us
static bool process_manager = false;	// an application has fetched an event


/*
 *  The items (BlueEmu.h)
 */

static void add_item(std::string &items, uint32 type, const std::string &data)
{
	const char name[4] = { char(type >> 24), char(type >> 16), char(type >> 8), char(type) };
	const uint32 length = data.size();
	items.append(name, 4);
	items.append((const char *)&length, 4);
	items.append(data);
}

/* Each item in turn; false at the end. */
static bool next_item(const std::string &items, size_t &at, uint32 &type, std::string &data)
{
	if (items.size() - at < 8)
		return false;
	const uint8 *p = (const uint8 *)items.data() + at;
	uint32 length;
	memcpy(&length, p + 4, 4);
	if (length > items.size() - at - 8)
		return false;
	type = FOURCC(p[0], p[1], p[2], p[3]);
	data = items.substr(at + 8, length);
	at += 8 + length;
	return true;
}

static Pictures all_items(const std::string &items, uint32 wanted)
{
	Pictures found;
	size_t at = 0;
	uint32 type;
	std::string data;
	while (next_item(items, at, type, data))
		if (type == wanted)
			found.push_back(data);
	return found;
}

static Scrap read_items(const std::string &items)
{
	Scrap scrap;
	size_t at = 0;
	uint32 type;
	std::string data;
	while (next_item(items, at, type, data))
		scrap[type] = data;
	return scrap;
}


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
	const uint32_t n = published_text.size() < max ? published_text.size() : max;
	memcpy(out, published_text.data(), n);
	pthread_mutex_unlock(&mutex);
	return n;
}

uint32_t BlueEmuScrap(uint8_t *out, uint32_t max)
{
	pthread_mutex_lock(&mutex);
	const uint32_t n = published.size() <= max ? published.size() : 0;
	memcpy(out, published.data(), n);
	pthread_mutex_unlock(&mutex);
	return n;
}

int BlueEmuSetScrap(const uint8_t *data, uint32_t length)
{
	pthread_mutex_lock(&mutex);
	host_items.assign((const char *)data, length);
	host_pending = true;
	pthread_mutex_unlock(&mutex);
	return 1;
}

void BlueEmuSetClipboard(const char *text, uint32_t length)
{
	std::string items;
	add_item(items, TEXT_TYPE, std::string(text, length < MAX_TEXT ? length : MAX_TEXT));
	BlueEmuSetScrap((const uint8_t *)items.data(), items.size());
}


/*
 *  Calls into the guest
 */

/*
 * A Toolbox trap with a stack based (Pascal) interface.  `sizes` has '4' for a
 * long or pointer and '2' for a word, in the order of the declaration; a
 * function's result comes first, as zero, and `result` is its size.  `d0` is
 * the selector of a dispatcher trap.
 */
static uint32 toolbox(const M68kRegisters *regs, uint16 trap, int result,
					  const char *sizes, const uint32 *values, uint32 d0 = 0)
{
	static std::map<uint32, uint32> stubs;
	static uint32 args = 0;
	if (args == 0)
		args = SheepMem::ReserveProc(64);
	uint32 &stub = stubs[trap << 8 | result];
	if (stub == 0) {
		uint8 code[] = {
			0x3f, 0x1a,					// next: move.w (a2)+,-(sp)
			0x51, 0xc9, 0xff, 0xfc,		// dbra		d1,next
			0x20, 0x02,					// move.l	d2,d0
			uint8(trap >> 8), uint8(trap),
			0x4e, 0x71,					// nop, or take the result
			M68K_RTS >> 8, M68K_RTS & 0xff
		};
		if (result != 0) {
			code[10] = result == 4 ? 0x20 : 0x30;	// move.l/w (sp)+,d0
			code[11] = 0x1f;
		}
		stub = SheepProc(code, sizeof(code));
	}
	uint32 words = 0;
	for (int i = 0; sizes[i]; i++) {
		// The stack grows down: a long's low word goes first
		WriteMacInt16(args + 2 * words++, values[i]);
		if (sizes[i] == '4')
			WriteMacInt16(args + 2 * words++, values[i] >> 16);
	}
	M68kRegisters r = *regs;
	r.a[2] = args;
	r.d[1] = words - 1;
	r.d[2] = d0;
	Execute68k(stub, &r);
	return result == 4 ? r.d[0] : r.d[0] & 0xffff;
}

/* Memory Manager traps, which take and give registers. */
static uint32 new_block(const M68kRegisters *regs, uint16 trap, uint32 size)
{
	M68kRegisters r = *regs;
	r.d[0] = size;
	Execute68kTrap(trap, &r);
	return r.a[0];
}

static void dispose(const M68kRegisters *regs, uint16 trap, uint32 block)
{
	M68kRegisters r = *regs;
	r.a[0] = block;
	Execute68kTrap(trap, &r);
}

enum { NEW_PTR_SYS = 0xa51e, DISPOSE_PTR = 0xa01f, NEW_HANDLE_SYS = 0xa522,
	DISPOSE_HANDLE = 0xa023 };

/* Room for the arguments of one call: a Str255, a Rect and two longs. */
enum { NAME = 0, RECT = 256, PORT = 264, DEVICE = 268, WORLD = 272, SCRATCH = 280 };

static uint32 scratch_area(void)
{
	static uint32 scratch = 0;
	if (scratch == 0)
		scratch = SheepMem::ReserveProc(SCRATCH);
	return scratch;
}

/* The names of the fonts the style scrap uses. */
static std::string font_names(const M68kRegisters *regs, const std::string &styl)
{
	const uint32 scratch = scratch_area();
	const uint8 *p = (const uint8 *)styl.data();
	std::map<uint16, std::string> names;
	const int runs = styl.size() >= 2 ? p[0] << 8 | p[1] : 0;

	for (int i = 0; i < runs && 2 + 20 * (i + 1) <= (int)styl.size(); i++) {
		const uint16 font = p[2 + 20 * i + 8] << 8 | p[2 + 20 * i + 9];
		if (names.count(font))
			continue;
		WriteMacInt8(scratch + NAME, 0);
		const uint32 a[] = { font, scratch + NAME };
		toolbox(regs, 0xa8ff, 0, "24", a);		// GetFontName
		const int length = ReadMacInt8(scratch + NAME);
		std::string name(length, 0);
		if (length)
			Mac2Host_memcpy(&name[0], scratch + NAME + 1, length);
		names[font] = name;
	}
	std::string table;
	for (std::map<uint16, std::string>::iterator i = names.begin(); i != names.end(); ++i) {
		table += char(i->first >> 8);
		table += char(i->first);
		table += char(i->second.size());
		table += i->second;
	}
	return table;
}

/* Puts the guest's numbers for the fonts "names" has into the style scrap,
   whose numbers are the host's. */
static void number_fonts(const M68kRegisters *regs, std::string &styl, const std::string &names)
{
	const uint32 scratch = scratch_area();
	std::map<uint16, uint16> number;

	for (size_t at = 0; at + 3 <= names.size(); ) {
		const uint16 host = (uint8)names[at] << 8 | (uint8)names[at + 1];
		const uint8 length = names[at + 2];
		if (at + 3 + length > names.size())
			break;
		const std::string name = names.substr(at + 3, length);
		at += 3 + length;
		WriteMacInt8(scratch + NAME, length);
		Host2Mac_memcpy(scratch + NAME + 1, name.data(), length);
		WriteMacInt16(scratch + RECT, 0);
		const uint32 a[] = { scratch + NAME, scratch + RECT };
		toolbox(regs, 0xa900, 0, "44", a);		// GetFNum
		uint16 font = ReadMacInt16(scratch + RECT);
		if (font == 0 && name != "Chicago")
			font = 3;							// Geneva, when it has no such font
		number[host] = font;
	}
	const int runs = styl.size() >= 2 ? (uint8)styl[0] << 8 | (uint8)styl[1] : 0;
	for (int i = 0; i < runs && 2 + 20 * (i + 1) <= (int)styl.size(); i++) {
		const size_t at = 2 + 20 * i + 8;
		const uint16 font = number[(uint8)styl[at] << 8 | (uint8)styl[at + 1]];
		styl[at] = char(font >> 8);
		styl[at + 1] = char(font);
	}
}

/* QDExtensions, _QDExtensions (0xab1d). */
static uint32 qd(const M68kRegisters *regs, uint32 selector, int result,
				 const char *sizes, const uint32 *values)
{
	return toolbox(regs, 0xab1d, result, sizes, values, selector);
}

/*
 * Draws a picture on white in a 32 bit offscreen world and gives the pixels,
 * as the 'Pixl' item.  Empty when it cannot be drawn.
 */
static std::string draw_picture(const M68kRegisters *regs, const std::string &pict)
{
	if (pict.size() < 10)
		return "";
	const uint8 *p = (const uint8 *)pict.data();
	int width = int16(p[8] << 8 | p[9]) - int16(p[4] << 8 | p[5]);
	int height = int16(p[6] << 8 | p[7]) - int16(p[2] << 8 | p[3]);
	if (width <= 0 || height <= 0)
		return "";
	const int longer = width > height ? width : height;
	if (longer > MAX_SIDE) {
		width = width * MAX_SIDE / longer;
		height = height * MAX_SIDE / longer;
		if (width < 1) width = 1;
		if (height < 1) height = 1;
	}

	const uint32 picture = new_block(regs, NEW_HANDLE_SYS, pict.size());
	if (picture == 0)
		return "";
	Host2Mac_memcpy(ReadMacInt32(picture), pict.data(), pict.size());

	const uint32 scratch = scratch_area(), rect = scratch + RECT;
	WriteMacInt32(rect, 0);
	WriteMacInt16(rect + 4, height);
	WriteMacInt16(rect + 6, width);
	WriteMacInt32(scratch + WORLD, 0);
	// NewGWorld(&world, 32, &rect, NULL, NULL, useTempMem)
	const uint32 a[] = { 0, scratch + WORLD, 32, rect, 0, 0, 4 };
	const uint32 error = qd(regs, 0x00160000, 2, "2424444", a);
	const uint32 world = ReadMacInt32(scratch + WORLD);
	std::string pixels;
	if (error == 0 && world != 0) {
		const uint32 b[] = { scratch + PORT, scratch + DEVICE };
		qd(regs, 0x00080005, 0, "44", b);		// GetGWorld
		const uint32 c[] = { 0, world };
		const uint32 map = qd(regs, 0x00040017, 4, "44", c);	// GetGWorldPixMap
		const uint32 d[] = { 0, map };
		if (map != 0 && (qd(regs, 0x00040001, 2, "24", d) & 0xff00) != 0) {	// LockPixels
			const uint32 e[] = { world, 0 };
			qd(regs, 0x00080006, 0, "44", e);	// SetGWorld
			const uint32 f[] = { rect };
			toolbox(regs, 0xa8a3, 0, "4", f);	// EraseRect
			const uint32 g[] = { picture, rect };
			toolbox(regs, 0xa8f6, 0, "44", g);	// DrawPicture
			const uint32 h[] = { ReadMacInt32(scratch + PORT), ReadMacInt32(scratch + DEVICE) };
			qd(regs, 0x00080006, 0, "44", h);	// SetGWorld
			const uint32 i[] = { 0, map };
			const uint32 base = qd(regs, 0x0004000f, 4, "44", i);	// GetPixBaseAddr
			const uint32 row = ReadMacInt16(ReadMacInt32(map) + 4) & 0x3fff;
			if (base != 0 && row >= uint32(width) * 4) {
				const uint32 size[2] = { uint32(width), uint32(height) };
				pixels.assign((const char *)size, 8);
				pixels.resize(8 + size_t(width) * height * 4);
				for (int y = 0; y < height; y++)
					Mac2Host_memcpy(&pixels[8 + size_t(width) * y * 4], base + row * y, width * 4);
			}
		}
		const uint32 j[] = { world };
		qd(regs, 0x00040004, 0, "4", j);		// DisposeGWorld
	}
	dispose(regs, DISPOSE_HANDLE, picture);
	return pixels;
}


/*
 *  Taking what the guest copied
 */

static void publish(const M68kRegisters *regs)
{
	dirty = false;
	if (copied.empty())
		return;
	// The same again is the Mac moving its scrap about, and what we put there
	// is not the guest's copy
	bool same = held_from_host || held.size() == copied.size();
	for (Scrap::iterator i = copied.begin(); same && i != copied.end(); ++i)
		same = held.count(i->first) && held[i->first] == i->second;
	if (same)
		return;
	held = copied;
	held_from_host = false;

	std::string items, text;
	if (copied.count(TEXT_TYPE)) {
		text = copied[TEXT_TYPE];
		add_item(items, TEXT_TYPE, text);
		if (copied.count(STYL_TYPE)) {
			add_item(items, STYL_TYPE, copied[STYL_TYPE]);
			add_item(items, FOURCC('F','n','a','m'), font_names(regs, copied[STYL_TYPE]));
		}
	}
	if (copied.count(PICT_TYPE)) {
		const std::string pixels = draw_picture(regs, copied[PICT_TYPE]);
		if (pixels.empty())
			fprintf(stderr, "Blue: could not draw the copied picture\n");
		else
			add_item(items, FOURCC('P','i','x','l'), pixels);
	}
	if (items.empty())
		return;

	pthread_mutex_lock(&mutex);
	published = items;
	published_text = text;
	host_pending = false;			// the newer copy wins
	serial++;
	pthread_mutex_unlock(&mutex);
}


/*
 *  Putting the waiting items on the guest's scrap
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

/*
 * How large a picture to hand over.  The scrap is kept in the zone of the
 * program in front unless it is in the system's, which grows; a PutScrap() that
 * does not fit leaves the guest's scrap unusable.  Pasting then takes a second
 * copy in the program's own memory, so only half of what is free will do, and
 * with the scrap elsewhere nothing says which program will paste it.
 */
static uint32 scrap_room(const M68kRegisters *regs)
{
	const uint32 spare = 128 * 1024;
	const uint32 scrap = ReadMacInt32(0x964);	// ScrapHandle
	if (scrap != 0) {
		M68kRegisters r = *regs;
		r.a[0] = scrap;
		Execute68kTrap(0xa126, &r);				// HandleZone
		if (r.a[0] == ReadMacInt32(0x2a6))		// SysZone
			return ANY_PICT;
	}
	M68kRegisters r = *regs;
	Execute68kTrap(0xa01c, &r);					// FreeMem
	return r.d[0] > spare ? (r.d[0] - spare) / 2 : 0;
}

/* One flavour; false when the guest has no memory for it. */
static bool put_item(const M68kRegisters *regs, uint32 type, const std::string &data)
{
	const uint32 area = new_block(regs, NEW_PTR_SYS, data.size() + 1);
	if (area == 0)
		return false;
	Host2Mac_memcpy(area, data.data(), data.size());
	const uint32 a[] = { 0, uint32(data.size()), type, area };
	putting = true;
	const uint32 error = toolbox(regs, 0xa9fe, 4, "4444", a);	// PutScrap
	putting = false;
	dispose(regs, DISPOSE_PTR, area);
	return error == 0;
}

static void put_waiting_items(const M68kRegisters *regs)
{
	pthread_mutex_lock(&mutex);
	const std::string items = host_items;
	host_items.clear();
	host_pending = false;
	pthread_mutex_unlock(&mutex);

	Scrap scrap = read_items(items);
	const Pictures pictures = all_items(items, PICT_TYPE);	// largest first
	scrap.erase(PICT_TYPE);
	if (scrap.count(TEXT_TYPE) && scrap.count(STYL_TYPE))
		number_fonts(regs, scrap[STYL_TYPE], scrap[FOURCC('F','n','a','m')]);
	else
		scrap.erase(STYL_TYPE);
	scrap.erase(FOURCC('F','n','a','m'));

	const uint32 none[] = { 0 };
	putting = true;
	/* A scrap written out to disk has no zone to measure and refuses pictures. */
	if (ReadMacInt32(0x964) == 0)				// ScrapHandle
		toolbox(regs, 0xa9fb, 4, "4", none);	// LoadScrap
	toolbox(regs, 0xa9fc, 4, "4", none);		// ZeroScrap
	putting = false;
	held.clear();
	held_from_host = true;
	copied.clear();
	dirty = false;
	static const uint32 order[] = { TEXT_TYPE, STYL_TYPE };
	for (int i = 0; i < 2; i++) {
		const uint32 type = order[i];
		if (!scrap.count(type))
			continue;
		if (put_item(regs, type, scrap[type]))
			held[type] = scrap[type];
		else
			fprintf(stderr, "Blue: the clipboard is too large for the guest (%u bytes)\n",
					(unsigned)scrap[type].size());
	}
	if (pictures.empty())
		return;
	const uint32 room = scrap_room(regs);
	for (size_t i = 0; i < pictures.size(); i++) {
		if (pictures[i].size() > room)
			continue;
		if (put_item(regs, PICT_TYPE, pictures[i]))
			held[PICT_TYPE] = pictures[i];
		return;
	}
	fprintf(stderr, "Blue: the guest has no room for the picture (%u bytes)\n",
			(unsigned)pictures.back().size());
}

static void deliver(const M68kRegisters *regs)
{
	pthread_mutex_lock(&mutex);
	const bool pending = host_pending;
	pthread_mutex_unlock(&mutex);
	/* A background application's scrap does not reach the others. */
	if (pending && is_front_process(regs))
		put_waiting_items(regs);
}

/* Called by patches/0004 from the guest's event loop. */
void BlueEmuClipboardHook(const M68kRegisters *regs)
{
	process_manager = true;
	if (dirty && is_front_process(regs))
		publish(regs);
	deliver(regs);
	BlueEmuLinksHook(regs);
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
	if (!putting) {
		copied.clear();
		dirty = false;
	}
}

void PutScrap(uint32 type, void *scrap, int32 length)
{
	if (putting || length < 0
		|| (type != TEXT_TYPE && type != STYL_TYPE && type != PICT_TYPE))
		return;
	const uint32 max = type == PICT_TYPE ? MAX_PICT : MAX_TEXT;
	if ((uint32)length > max) {
		if (type != TEXT_TYPE)		// half a picture is none
			return;
		length = max;
	}
	copied[type].assign((const char *)scrap, length);
	if (!process_manager) {
		// The clipboard kept from the last session being restored, which
		// nobody has just copied: it must not replace the host's
		held[type] = copied[type];
		return;
	}
	dirty = true;
}

/* Before the guest reads its scrap. */
void GetScrap(void **handle, uint32 type, int32 offset)
{
	if ((type != TEXT_TYPE && type != PICT_TYPE) || putting || !process_manager)
		return;
	M68kRegisters regs;
	memset(&regs, 0, sizeof(regs));
	regs.a[5] = ReadMacInt32(0x904);	// CurrentA5
	deliver(&regs);
}
