/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * Which programs run in the guest, with their icons, for Blue to show in the
 * Dock and on their windows.  Twice a second, from the guest's event loop
 * (open_blue.cpp), the Process Manager is asked for the programs; for each
 * new one its file is found, and the best icon in that file, else the one the
 * Desktop Manager has.
 */

#include "sysdeps.h"

#include <pthread.h>
#include <string.h>
#include <string>
#include <deque>
#include <map>
#include <vector>

#include "cpu_emulation.h"
#include "emul_op.h"
#include "macos_util.h"
#include "main.h"
#include "thunks.h"

#include "BlueEmu.h"

/* In open_blue.cpp. */
extern void BlueEmuSetFront(const M68kRegisters *regs, uint32 psn);
extern void BlueEmuSendQuit(const M68kRegisters *regs, uint32 psn, uint32 target,
							uint32 event, uint32 reply);

static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static std::vector<BlueEmuApp> running;
static std::deque<uint64_t> to_front, to_quit;

/* Offsets into the scratch area in guest memory. */
enum {
	PSN = 0,
	INFO = 8,		// ProcessInfoRec, 60 bytes
	NAME = 68,		// Str32
	SPEC = 102,		// FSSpec, 70 bytes
	PB = 172,		// DTPBRec, 104 bytes
	ICON = 280,		// an icon, 1024 bytes
	TARGET = 1304,	// AEDescs, 8 bytes each
	EVENT = 1312,
	REPLY = 1320,
	CATALOG = 1328,	// CInfoPBRec, 108 bytes
	PART = 1436,	// Str255
	BUFFER = 1692,	// for reading resource forks
	SIZE = BUFFER + 4096
};
static uint32 scratch = 0;

void BlueEmuFrontApp(uint64_t app)
{
	pthread_mutex_lock(&mutex);
	to_front.push_back(app);
	pthread_mutex_unlock(&mutex);
}

void BlueEmuQuitApp(uint64_t app)
{
	pthread_mutex_lock(&mutex);
	to_quit.push_back(app);
	pthread_mutex_unlock(&mutex);
}

int BlueEmuApps(BlueEmuApp *out, int max)
{
	pthread_mutex_lock(&mutex);
	const int n = (int)running.size() < max ? (int)running.size() : max;
	if (n > 0)
		memcpy(out, &running[0], n * sizeof(BlueEmuApp));
	pthread_mutex_unlock(&mutex);
	return n;
}

static bool next_process(const M68kRegisters *regs)
{
	static const uint8 next_template[] = {
		0x55, 0x8f,					// subq.l	#2,sp
		0x2f, 0x0a,					// move.l	a2,-(sp)		serial number
		0x3f, 0x3c, 0x00, 0x38,		// move.w	#$38,-(sp)		GetNextProcess
		0xa8, 0x8f,					// _OSDispatch
		0x30, 0x1f,					// move.w	(sp)+,d0
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	BUILD_SHEEPSHAVER_PROCEDURE(next);
	M68kRegisters r = *regs;
	r.a[2] = scratch + PSN;
	Execute68k(next, &r);
	return (int16)r.d[0] == 0;
}

static bool process_information(const M68kRegisters *regs)
{
	static const uint8 information_template[] = {
		0x55, 0x8f,					// subq.l	#2,sp
		0x2f, 0x0a,					// move.l	a2,-(sp)		serial number
		0x2f, 0x0b,					// move.l	a3,-(sp)		information
		0x3f, 0x3c, 0x00, 0x3a,		// move.w	#$3a,-(sp)		GetProcessInformation
		0xa8, 0x8f,					// _OSDispatch
		0x30, 0x1f,					// move.w	(sp)+,d0
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	BUILD_SHEEPSHAVER_PROCEDURE(information);
	Mac_memset(scratch + INFO, 0, 60);
	WriteMacInt32(scratch + INFO, 60);					// processInfoLength
	WriteMacInt32(scratch + INFO + 4, scratch + NAME);	// processName
	WriteMacInt32(scratch + INFO + 56, scratch + SPEC);	// processAppSpec
	M68kRegisters r = *regs;
	r.a[2] = scratch + PSN;
	r.a[3] = scratch + INFO;
	Execute68k(information, &r);
	return (int16)r.d[0] == 0;
}

/* One call of the Desktop Manager on the parameter block. */
static bool desktop_manager(const M68kRegisters *regs, int selector)
{
	static const uint8 path_template[] = {
		0x20, 0x4a,					// movea.l	a2,a0
		0x70, 0x20,					// moveq	#$20,d0			PBDTGetPath
		0xa2, 0x60,					// _HFSDispatch
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	static const uint8 icon_template[] = {
		0x20, 0x4a,					// movea.l	a2,a0
		0x70, 0x23,					// moveq	#$23,d0			PBDTGetIcon
		0xa2, 0x60,					// _HFSDispatch
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	BUILD_SHEEPSHAVER_PROCEDURE(path);
	BUILD_SHEEPSHAVER_PROCEDURE(icon);
	M68kRegisters r = *regs;
	r.a[2] = scratch + PB;
	Execute68k(selector == 0x20 ? path : icon, &r);
	return (int16)ReadMacInt16(scratch + PB + 16) == 0;	// ioResult
}

/* One of the program's icons from the desktop database, into the scratch area. */
static bool get_icon(const M68kRegisters *regs, int16 database, uint8 type, uint32 size)
{
	Mac_memset(scratch + PB, 0, 104);
	WriteMacInt16(scratch + PB + 24, database);			// ioDTRefNum
	WriteMacInt32(scratch + PB + 32, scratch + ICON);	// ioDTBuffer
	WriteMacInt32(scratch + PB + 36, size);				// ioDTReqCount
	WriteMacInt8(scratch + PB + 45, type);				// ioIconType
	WriteMacInt32(scratch + PB + 52, ReadMacInt32(scratch + INFO + 20));	// creator
	WriteMacInt32(scratch + PB + 56, ReadMacInt32(scratch + INFO + 16));	// file type
	return desktop_manager(regs, 0x23);
}

/* The colours of the guest's standard 8-bit palette. */
static uint32 colour(uint8 index)
{
	static const uint8 ramp[] = { 0xee, 0xdd, 0xbb, 0xaa, 0x88, 0x77, 0x55, 0x44, 0x22, 0x11 };

	if (index < 215)
		return (uint32)(5 - index / 36) * 0x330000
			| (uint32)(5 - index / 6 % 6) * 0x3300 | (uint32)(5 - index % 6) * 0x33;
	if (index == 255)
		return 0;
	const uint32 v = ramp[(index - 215) % 10];
	switch ((index - 215) / 10) {
	case 0: return v << 16;
	case 1: return v << 8;
	case 2: return v;
	}
	return v * 0x010101;
}

/* The colours of the guest's standard 4-bit palette. */
static const uint32 colour4[16] = {
	0xffffff, 0xfcf305, 0xff6402, 0xdd0806, 0xf20884, 0x4600a5, 0x0000d4, 0x02abea,
	0x1fb714, 0x006411, 0x562c05, 0x90713a, 0xc0c0c0, 0x808080, 0x404040, 0x000000
};

/* One trap on the parameter block at pb; its ioResult. */
static int16 file_trap(const M68kRegisters *regs, uint32 code, uint32 pb)
{
	M68kRegisters r = *regs;
	r.a[2] = pb;
	Execute68k(code, &r);
	return (int16)ReadMacInt16(pb + 16);
}

/* The name of a directory and the one it is in (PBGetCatInfo). */
static bool directory(const M68kRegisters *regs, int16 volume, uint32 id,
					  std::string &name, uint32 &parent)
{
	static const uint8 catalog_template[] = {
		0x20, 0x4a,					// movea.l	a2,a0
		0x70, 0x09,					// moveq	#9,d0			PBGetCatInfo
		0xa2, 0x60,					// _HFSDispatch
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	BUILD_SHEEPSHAVER_PROCEDURE(catalog);
	Mac_memset(scratch + CATALOG, 0, 108);
	WriteMacInt32(scratch + CATALOG + 18, scratch + PART);	// ioNamePtr
	WriteMacInt16(scratch + CATALOG + 22, volume);			// ioVRefNum
	WriteMacInt16(scratch + CATALOG + 28, 0xffff);			// ioFDirIndex: the directory itself
	WriteMacInt32(scratch + CATALOG + 48, id);				// ioDrDirID
	if (file_trap(regs, catalog, scratch + CATALOG) != 0)
		return false;
	char part[256];
	const int length = ReadMacInt8(scratch + PART);
	Mac2Host_memcpy(part, scratch + PART + 1, length);
	name.assign(part, length);
	parent = ReadMacInt32(scratch + CATALOG + 100);			// ioDrParID
	return true;
}

/* The program's file as "Volume:Folder:Name", for opening it another time. */
static void read_path(const M68kRegisters *regs, BlueEmuApp &app)
{
	const int16 volume = ReadMacInt16(scratch + SPEC);
	uint32 id = ReadMacInt32(scratch + SPEC + 2);
	char leaf[64];
	const int length = ReadMacInt8(scratch + SPEC + 6) & 63;
	Mac2Host_memcpy(leaf, scratch + SPEC + 7, length);
	std::string path(leaf, length);

	// Up to the root directory (2), whose name is the volume's
	for (int depth = 0; depth < 32; depth++) {
		std::string name;
		uint32 parent;
		if (!directory(regs, volume, id, name, parent))
			return;
		path = name + ":" + path;
		if (id == 2) {
			if (path.size() < sizeof(app.path))
				memcpy(app.path, path.c_str(), path.size() + 1);
			return;
		}
		id = parent;
	}
}

/* A resource fork open for reading beside the program that has it open. */
struct Fork {
	const M68kRegisters *regs;
	int16 ref;

	bool read(uint32 offset, uint32 length, std::vector<uint8> &out)
	{
		static const uint8 read_template[] = {
			0x20, 0x4a,					// movea.l	a2,a0
			0xa0, 0x02,					// _Read
			M68K_RTS >> 8, M68K_RTS & 0xff
		};
		BUILD_SHEEPSHAVER_PROCEDURE(read);
		if (length > 0x100000)
			return false;
		out.resize(length);
		for (uint32 done = 0; done < length; ) {
			const uint32 chunk = length - done < 4096 ? length - done : 4096;
			Mac_memset(scratch + PB, 0, 50);
			WriteMacInt16(scratch + PB + 24, ref);
			WriteMacInt32(scratch + PB + 32, scratch + BUFFER);	// ioBuffer
			WriteMacInt32(scratch + PB + 36, chunk);			// ioReqCount
			WriteMacInt16(scratch + PB + 44, 1);				// from the start
			WriteMacInt32(scratch + PB + 46, offset + done);
			if (file_trap(regs, read, scratch + PB) != 0)
				return false;
			Mac2Host_memcpy(&out[done], scratch + BUFFER, chunk);
			done += chunk;
		}
		return true;
	}
};

static uint32 be32(const std::vector<uint8> &d, size_t at)
{
	return at + 4 <= d.size() ? (uint32)d[at] << 24 | d[at + 1] << 16 | d[at + 2] << 8 | d[at + 3] : 0;
}

static uint32 be16(const std::vector<uint8> &d, size_t at)
{
	return at + 2 <= d.size() ? d[at] << 8 | d[at + 1] : 0;
}

/* Where each resource of the types below is in the fork. */
typedef std::map<std::pair<uint32, int16>, uint32> ResourceMap;

/* The pictures of one icon, by type: the resources with one number. */
typedef std::map<uint32, std::vector<uint8> > Family;

static const uint32 family_types[] = {
	FOURCC('i','t','3','2'), FOURCC('t','8','m','k'),
	FOURCC('i','h','3','2'), FOURCC('h','8','m','k'),
	FOURCC('i','l','3','2'), FOURCC('l','8','m','k'),
	FOURCC('i','c','h','8'), FOURCC('i','c','h','4'), FOURCC('i','c','h','#'),
	FOURCC('i','c','l','8'), FOURCC('i','c','l','4'), FOURCC('I','C','N','#')
};

static bool read_map(Fork &fork, ResourceMap &out, uint32 &data)
{
	std::vector<uint8> header, map;
	if (!fork.read(0, 16, header))
		return false;
	data = be32(header, 0);
	if (be32(header, 12) > 0x40000 || !fork.read(be32(header, 4), be32(header, 12), map))
		return false;
	const size_t types = be16(map, 24);
	const int count = (int16)be16(map, types) + 1;
	for (int i = 0; i < count && types + 2 + 8 * (i + 1) <= map.size(); i++) {
		const size_t entry = types + 2 + 8 * i;
		const uint32 type = be32(map, entry);
		const int n = be16(map, entry + 4) + 1;
		for (int j = 0; j < n; j++) {
			const size_t ref = types + be16(map, entry + 6) + 12 * j;
			if (ref + 12 > map.size())
				break;
			if (!(map[ref + 4] & 0x01))		// compressed ones are left alone
				out[std::make_pair(type, (int16)be16(map, ref))] = be32(map, ref + 4) & 0xffffff;
		}
	}
	return true;
}

static bool resource(Fork &fork, const ResourceMap &map, uint32 data, uint32 type, int16 id,
					 std::vector<uint8> &out)
{
	ResourceMap::const_iterator found = map.find(std::make_pair(type, id));
	std::vector<uint8> length;
	if (found == map.end() || !fork.read(data + found->second, 4, length))
		return false;
	return fork.read(data + found->second + 4, be32(length, 0), out);
}

/* The number of the icon the program's bundle names for its own file type,
   'APPL' for most. */
static bool bundle_icon(Fork &fork, const ResourceMap &map, uint32 data, uint32 kind, int16 &id)
{
	for (ResourceMap::const_iterator b = map.lower_bound(std::make_pair((uint32)FOURCC('B','N','D','L'), (int16)-32768));
		 b != map.end() && b->first.first == FOURCC('B','N','D','L'); ++b) {
		std::vector<uint8> bundle;
		if (!resource(fork, map, data, FOURCC('B','N','D','L'), b->first.second, bundle))
			continue;
		std::map<uint32, std::map<uint16, int16> > lists;	// type -> local -> resource
		size_t at = 8;
		for (int t = (int16)be16(bundle, 6); t >= 0 && at + 6 <= bundle.size(); t--) {
			const uint32 type = be32(bundle, at);
			int n = (int16)be16(bundle, at + 4) + 1;
			at += 6;
			for (; n > 0 && at + 4 <= bundle.size(); n--, at += 4)
				lists[type][be16(bundle, at)] = be16(bundle, at + 2);
		}
		const std::map<uint16, int16> &files = lists[FOURCC('F','R','E','F')];
		for (std::map<uint16, int16>::const_iterator f = files.begin(); f != files.end(); ++f) {
			std::vector<uint8> ref;
			if (resource(fork, map, data, FOURCC('F','R','E','F'), f->second, ref)
				&& be32(ref, 0) == kind
				&& lists[FOURCC('I','C','N','#')].count(be16(ref, 4))) {
				id = lists[FOURCC('I','C','N','#')][be16(ref, 4)];
				return true;
			}
		}
	}
	return false;
}

/* The pictures numbered id: an 'icns' resource holds them all, else each is
   a resource of its own. */
static bool read_family(Fork &fork, const ResourceMap &map, uint32 data, int16 id, Family &family)
{
	std::vector<uint8> icns;
	if (resource(fork, map, data, FOURCC('i','c','n','s'), id, icns)) {
		for (size_t at = 8; at + 8 <= icns.size(); ) {
			const uint32 length = be32(icns, at + 4);
			if (length < 8 || length > icns.size() - at)
				break;
			family[be32(icns, at)].assign(icns.begin() + at + 8, icns.begin() + at + length);
			at += length;
		}
	}
	for (size_t i = 0; i < sizeof(family_types) / sizeof(family_types[0]); i++) {
		std::vector<uint8> one;
		if (!family.count(family_types[i]) && resource(fork, map, data, family_types[i], id, one))
			family[family_types[i]].swap(one);
	}
	return !family.empty();
}

/* A 24-bit picture: the channels one after another, run length coded, or
   else four bytes a pixel. */
static bool unpack(const std::vector<uint8> &in, int pixels, size_t at, uint32 *out)
{
	if (in.size() == (size_t)pixels * 4) {
		for (int i = 0; i < pixels; i++)
			out[i] = be32(in, 4 * i) & 0xffffff;
		return true;
	}
	memset(out, 0, pixels * 4);
	for (int shift = 16; shift >= 0; shift -= 8)
		for (int n = 0; n < pixels; ) {
			if (at >= in.size())
				return false;
			const int c = in[at++];
			const int length = c & 0x80 ? c - 125 : c + 1;
			if (n + length > pixels || at + (c & 0x80 ? 1 : length) > in.size())
				return false;
			for (int i = 0; i < length; i++)
				out[n++] |= (uint32)in[c & 0x80 ? at : at + i] << shift;
			at += c & 0x80 ? 1 : length;
		}
	return true;
}

/* Puts the best picture of the family into app; its depth, 0 for none. */
static int best_icon(Family &family, BlueEmuApp &app)
{
	static const struct {
		uint32 type;
		int size, depth;
	} choice[] = {
		{ FOURCC('i','t','3','2'), 128, 32 }, { FOURCC('i','h','3','2'), 48, 32 },
		{ FOURCC('i','l','3','2'), 32, 32 }, { FOURCC('i','c','h','8'), 48, 8 },
		{ FOURCC('i','c','h','4'), 48, 4 }, { FOURCC('i','c','l','8'), 32, 8 },
		{ FOURCC('i','c','l','4'), 32, 4 }, { FOURCC('i','c','h','#'), 48, 1 },
		{ FOURCC('I','C','N','#'), 32, 1 }
	};

	for (size_t c = 0; c < sizeof(choice) / sizeof(choice[0]); c++) {
		if (!family.count(choice[c].type))
			continue;
		const std::vector<uint8> &picture = family[choice[c].type];
		const int size = choice[c].size, pixels = size * size, depth = choice[c].depth;
		if (depth == 32) {
			if (!unpack(picture, pixels, size == 128 ? 4 : 0, app.icon))
				continue;
		} else if (picture.size() < (size_t)pixels * depth / 8) {
			continue;
		} else {
			for (int i = 0; i < pixels; i++)
				app.icon[i] = depth == 8 ? colour(picture[i])
					: depth == 4 ? colour4[picture[i / 2] >> (i & 1 ? 0 : 4) & 15]
					: picture[i / 8] & 0x80 >> i % 8 ? 0 : 0xffffff;
		}

		// Its mask: 8 bits with the 24-bit pictures, else 1 bit
		const std::vector<uint8> &soft = family[size == 128 ? FOURCC('t','8','m','k')
			: size == 48 ? FOURCC('h','8','m','k') : FOURCC('l','8','m','k')];
		const std::vector<uint8> &hard = family[size == 48 ? FOURCC('i','c','h','#') : FOURCC('I','C','N','#')];
		if (depth == 32 && soft.size() >= (size_t)pixels) {
			for (int i = 0; i < pixels; i++)
				app.icon[i] |= (uint32)soft[i] << 24;
		} else if (size != 128 && hard.size() >= (size_t)pixels / 4) {
			for (int i = 0; i < pixels; i++)
				if (hard[pixels / 8 + i / 8] & 0x80 >> i % 8)
					app.icon[i] |= 0xff000000;
		} else {
			continue;
		}
		app.iconSize = size;
		return depth;
	}
	return 0;
}

/* The icon from the program's own file: the custom one if it was given one,
   else the one its bundle names. */
static int file_icon(const M68kRegisters *regs, BlueEmuApp &app)
{
	static const uint8 open_template[] = {
		0x20, 0x4a,					// movea.l	a2,a0
		0xa2, 0x0a,					// _HOpenRF
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	static const uint8 close_template[] = {
		0x20, 0x4a,					// movea.l	a2,a0
		0xa0, 0x01,					// _Close
		M68K_RTS >> 8, M68K_RTS & 0xff
	};
	BUILD_SHEEPSHAVER_PROCEDURE(open);
	BUILD_SHEEPSHAVER_PROCEDURE(close);

	Mac_memset(scratch + PB, 0, 52);
	WriteMacInt32(scratch + PB + 18, scratch + SPEC + 6);			// ioNamePtr
	WriteMacInt16(scratch + PB + 22, ReadMacInt16(scratch + SPEC));	// ioVRefNum
	WriteMacInt8(scratch + PB + 27, 1);								// fsRdPerm
	WriteMacInt32(scratch + PB + 48, ReadMacInt32(scratch + SPEC + 2));	// ioDirID
	if (file_trap(regs, open, scratch + PB) != 0)
		return 0;
	Fork fork = { regs, (int16)ReadMacInt16(scratch + PB + 24) };

	ResourceMap map;
	uint32 data = 0;
	int got = 0;
	if (read_map(fork, map, data)) {
		// Where the bundle names none, 128 is the usual number; the Finder
		// has other things there
		int16 numbers[3] = { -16455, -16455, app.finder ? -16455 : 128 };
		bundle_icon(fork, map, data, ReadMacInt32(scratch + INFO + 16), numbers[1]);
		for (int i = 0; i < 3 && !got; i++) {
			Family family;
			if (read_family(fork, map, data, numbers[i], family))
				got = best_icon(family, app);
		}
	}
	Mac_memset(scratch + PB, 0, 50);
	WriteMacInt16(scratch + PB + 24, fork.ref);
	file_trap(regs, close, scratch + PB);
	return got;
}

/* The icon the Desktop Manager has, which the Finder shows; if colourOnly,
   nothing unless it is in colour. */
static void database_icon(const M68kRegisters *regs, BlueEmuApp &app, bool colourOnly)
{
	Mac_memset(scratch + PB, 0, 104);
	WriteMacInt16(scratch + PB + 22, ReadMacInt16(scratch + SPEC));	// ioVRefNum
	if (!desktop_manager(regs, 0x20))
		return;
	const int16 database = ReadMacInt16(scratch + PB + 24);

	// The black and white icon and its mask, which every icon has
	if (!get_icon(regs, database, 1, 256))
		return;
	uint8 bits[256];
	Mac2Host_memcpy(bits, scratch + ICON, sizeof(bits));
	const bool colours = get_icon(regs, database, 3, 1024);
	if (colourOnly && !colours)
		return;

	for (int i = 0; i < 1024; i++) {
		const int bit = 0x80 >> (i % 8);
		app.icon[i] = !(bits[128 + i / 8] & bit) ? 0
			: 0xff000000 | (colours ? colour(ReadMacInt8(scratch + ICON + i))
				: (bits[i / 8] & bit) ? 0 : 0xffffff);
	}
	app.iconSize = 32;
}

/* Asks a program to quit, as the Finder does when the guest shuts down. */
static void quit(const M68kRegisters *regs, uint64_t app)
{
	WriteMacInt32(scratch + PSN, app >> 32);
	WriteMacInt32(scratch + PSN + 4, (uint32)app);
	Mac_memset(scratch + TARGET, 0, SIZE - TARGET);
	BlueEmuSendQuit(regs, scratch + PSN, scratch + TARGET, scratch + EVENT, scratch + REPLY);
}

void BlueEmuAppsHook(const M68kRegisters *regs)
{
	static uint32 last = 0;				// Guest Ticks
	static std::map<uint64_t, BlueEmuApp> known;

	if (scratch == 0)
		scratch = SheepMem::ReserveProc(SIZE);

	pthread_mutex_lock(&mutex);
	std::deque<uint64_t> front, quits;
	front.swap(to_front);
	quits.swap(to_quit);
	pthread_mutex_unlock(&mutex);
	for (size_t i = 0; i < quits.size(); i++)
		quit(regs, quits[i]);
	if (!front.empty()) {
		WriteMacInt32(scratch + PSN, front.back() >> 32);
		WriteMacInt32(scratch + PSN + 4, (uint32)front.back());
		BlueEmuSetFront(regs, scratch + PSN);
	}

	const uint32 ticks = ReadMacInt32(0x16a);
	if (ticks - last < 30)
		return;
	last = ticks;

	std::vector<BlueEmuApp> now;
	std::map<uint64_t, BlueEmuApp> kept;
	Mac_memset(scratch + PSN, 0, 8);		// kNoProcess: from the first one
	while (now.size() < BlueEmuAppMax && next_process(regs)) {
		if (!process_information(regs))
			continue;
		// Not those without windows of their own
		if (ReadMacInt32(scratch + INFO + 24) & 0x400)		// modeOnlyBackground
			continue;
		const uint64_t id = (uint64_t)ReadMacInt32(scratch + PSN) << 32
			| ReadMacInt32(scratch + PSN + 4);
		std::map<uint64_t, BlueEmuApp>::iterator found = known.find(id);
		static BlueEmuApp app;		// too big for this thread's stack
		if (found != known.end()) {
			app = found->second;
		} else {
			memset(&app, 0, sizeof(app));
			app.id = id;
			int length = ReadMacInt8(scratch + NAME);
			if (length > (int)sizeof(app.name) - 1)
				length = sizeof(app.name) - 1;
			Mac2Host_memcpy(app.name, scratch + NAME + 1, length);
			app.finder = ReadMacInt32(scratch + INFO + 16) == FOURCC('F','N','D','R');
			app.partition = ReadMacInt32(scratch + INFO + 28);		// processLocation
			app.partitionSize = ReadMacInt32(scratch + INFO + 32);	// processSize
			// None of these overwrites what next_process() needs
			read_path(regs, app);
			// A file with black and white art only may be shown in colour
			// by the Finder, out of its database
			const int depth = file_icon(regs, app);
			if (depth < 4)
				database_icon(regs, app, depth != 0);
		}
		kept[id] = app;
		now.push_back(app);
	}
	known.swap(kept);

	pthread_mutex_lock(&mutex);
	running.swap(now);
	pthread_mutex_unlock(&mutex);
}
