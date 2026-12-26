/*
 * Copyright (c) 2026 Simon Peter
 * Follows the operating system glue of Mini vMac,
 * (C) 2001-2020 Paul C. Pratt and others.
 *
 * SPDX-License-Identifier: GPL-2.0-only
 */

/*
 * Mini vMac's operating system glue for running inside Blue: no window, no
 * event loop and no dialogs of its own.  It takes the place of OSGLUXWN.c.
 */

#include "OSGCOMUI.h"
#include "OSGCOMUD.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "blue.h"

int BlueScreenWidth = 1024, BlueScreenHeight = 768;

GLOBALOSGLUPROC MyMoveBytes(anyp srcPtr, anyp destPtr, si5b byteCount)
{
	(void) memcpy((char *)destPtr, (char *)srcPtr, byteCount);
}

#include "INTLCHAR.h"
#include "COMOSGLU.h"
#include "PBUFSTDC.h"

#include "PROGMAIN.h"

extern ui3p RAM;
#include "CNFUDPIC.h"     /* for the size of the RAM */

#define kRAM_Size (kRAMa_Size + kRAMb_Size)

/* --- disks --- */

/* The Mac lets go of the disk it started from only when it shuts down or
   restarts: the tick this happened on and the guest's own count then. */
static ui5b LetGo = 0;
static ui5b LetGoTicks = 0;

static ui5b GuestTicks(void)
{
	/* Ticks, in low memory: 60ths of a second since the Mac started. */
	return do_get_mem_long(RAM + 0x016a);
}

GLOBALOSGLUFUNC tMacErr vSonyTransfer(blnr IsWrite, ui3p Buffer,
	tDrive Drive_No, ui5r Sony_Start, ui5r Sony_Count,
	ui5r *Sony_ActCount)
{
	ui5r done = BlueHostDriveTransfer(Drive_No, IsWrite, Buffer,
		Sony_Start, Sony_Count);

	if (nullpr != Sony_ActCount) {
		*Sony_ActCount = done;
	}
	return done == Sony_Count ? mnvm_noErr : mnvm_miscErr;
}

GLOBALOSGLUFUNC tMacErr vSonyGetSize(tDrive Drive_No, ui5r *Sony_Count)
{
	*Sony_Count = BlueHostDriveSize(Drive_No);
	return mnvm_noErr;
}

GLOBALOSGLUFUNC tMacErr vSonyEject(tDrive Drive_No)
{
	DiskEjectedNotify(Drive_No);
	BlueHostDriveClose(Drive_No, 1);
	if (0 == Drive_No) {
		LetGo = OnTrueTime | 1;
		LetGoTicks = GuestTicks();
	}
	return mnvm_noErr;
}

GLOBALOSGLUFUNC tMacErr vSonyEjectDelete(tDrive Drive_No)
{
	return vSonyEject(Drive_No);
}

GLOBALOSGLUFUNC tMacErr vSonyGetName(tDrive Drive_No, tPbuf *r)
{
	UnusedParam(Drive_No);
	UnusedParam(r);
	return mnvm_miscErr;
}

GLOBALOSGLUPROC WarnMsgUnsupportedDisk(void)
{
	fprintf(stderr, "Blue: Mini vMac does not know a disk's format\n");
}

static blnr FinderRuns(void)
{
	/* CurApName, a Pascal string in low memory. */
	return 0 == memcmp(RAM + 0x0910, "\006Finder", 7);
}

static void Insert(int drive)
{
	int got = BlueHostDriveOpen(drive);

	if (got != 0) {
		DiskInsertNotify(drive, got == 2);
	}
}

/*
 * The boot disk goes in first and at once, so that it is the one the Mac
 * starts from; the others wait for the Finder.
 */
static void WatchDrives(void)
{
	static blnr finder = falseblnr;
	int i;

	if (LetGo != 0) {
		if (GuestTicks() < LetGoTicks) {
			/* The count began again, so the Mac is restarting. */
			LetGo = 0;
			finder = falseblnr;
			Insert(0);
		} else if ((si5b)(OnTrueTime - LetGo) > 5 * 60) {
			ForceMacOff = trueblnr;         /* it has shut down */
		}
		return;
	}
	if (! finder) {
		finder = FinderRuns();
	}
	for (i = 1; finder && i < BlueHostDrives() && i < NumDrives; ++i) {
		if (! vSonyIsInserted(i)) {
			Insert(i);
		} else if (BlueHostDriveGone(i)) {
			DiskEjectedNotify(i);
			BlueHostDriveClose(i, 0);
		}
	}
}

/* --- the screen --- */

GLOBALOSGLUPROC DoneWithDrawingForTick(void)
{
	static unsigned ticks = 0;

	if (++ticks % 2 == 0) {
		BlueHostFrame(screencomparebuff);
	}
}

/* --- sound --- */

#define kLnBlockLen 9
#define kBlockLen (1 << kLnBlockLen)

static ui3b SoundBlock[kBlockLen];
static unsigned SoundFill = 0;

GLOBALOSGLUFUNC tpSoundSamp MySound_BeginWrite(ui4r n, ui4r *actL)
{
	if (n > kBlockLen - SoundFill) {
		n = kBlockLen - SoundFill;
	}
	*actL = n;
	return SoundBlock + SoundFill;
}

GLOBALOSGLUPROC MySound_EndWrite(ui4r actL)
{
	SoundFill += actL;
	if (SoundFill >= kBlockLen) {
		BlueHostSound(SoundBlock, kBlockLen);
		SoundFill = 0;
	}
}

/* --- clipboard: Blue reads the Mac's scrap itself --- */

GLOBALOSGLUFUNC tMacErr HTCEexport(tPbuf i)
{
	PbufDispose(i);
	return mnvm_miscErr;
}

GLOBALOSGLUFUNC tMacErr HTCEimport(tPbuf *r)
{
	UnusedParam(r);
	return mnvm_miscErr;
}

/* --- time --- */

#define kTickNanos 16626000L    /* 60.15 ticks a second */

static ui5b TrueEmulatedTime = 0;
static struct timespec Next;

static long long NanosPast(void)
{
	struct timespec now;

	clock_gettime(CLOCK_MONOTONIC, &now);
	return (now.tv_sec - Next.tv_sec) * 1000000000LL
		+ (now.tv_nsec - Next.tv_nsec);
}

static void NextTick(void)
{
	Next.tv_nsec += kTickNanos;
	if (Next.tv_nsec >= 1000000000L) {
		Next.tv_nsec -= 1000000000L;
		++Next.tv_sec;
	}
}

static void RestartClock(void)
{
	clock_gettime(CLOCK_MONOTONIC, &Next);
	NextTick();
}

static void UpdateTrueEmulatedTime(void)
{
	long long past = NanosPast();

	if (past > 16 * kTickNanos || past < -16 * kTickNanos) {
		/* Too far behind, or suspended: forget what was missed. */
		++TrueEmulatedTime;
		RestartClock();
		return;
	}
	for (; past >= 0; past -= kTickNanos) {
		++TrueEmulatedTime;
		NextTick();
	}
}

static void SetMacDate(void)
{
	time_t now = time(NULL);
	struct tm local;

	localtime_r(&now, &local);
	/* The Mac counts local time in seconds since 1904. */
	CurMacDateInSeconds = (ui5b)(now + local.tm_gmtoff + 2082844800L);
}

/* --- the emulator's main loop calls these --- */

GLOBALOSGLUFUNC blnr ExtraTimeNotOver(void)
{
	UpdateTrueEmulatedTime();
	return TrueEmulatedTime == OnTrueTime;
}

GLOBALOSGLUPROC WaitForNextTick(void)
{
	BlueInput in;

	for (;;) {
		BlueHostPausePoint();
		if (ForceMacOff) {
			return;
		}
		if (! ExtraTimeNotOver()) {
			break;
		}
		{
			long long wait = - NanosPast();

			if (wait > 0) {
				usleep(wait / 1000);
			}
		}
	}

	SetMacDate();
	BlueHostTick();
	WatchDrives();
	/* Mini vMac's queue holds 16 events and drops what does not fit, so
	   the rest waits on the host's side. */
	while (MyEvtQIn - MyEvtQOut < MyEvtQSz - 1 && BlueHostInput(&in)) {
		if (BlueInputMove == in.kind) {
			MyMousePositionSet(in.x, in.y);
		} else if (BlueInputButton == in.kind) {
			MyMouseButtonSet(in.down != 0);
		} else {
			Keyboard_UpdateKeyMap(in.x, in.down != 0);
		}
	}
	if (MyEvtQNeedRecover) {
		MyEvtQNeedRecover = falseblnr;
		MyEvtQTryRecoverFromFull();
	}

	OnTrueTime = TrueEmulatedTime;
}

/* --- starting --- */

static blnr LoadMacRom(const char *path)
{
	FILE *f = fopen(path, "rb");
	blnr ok = falseblnr;

	if (NULL != f) {
		if (fread(ROM, 1, kROM_Size, f) == kROM_Size) {
			ui5r sum = do_get_mem_long(ROM);

			ok = sum == kRomCheckSum1 || sum == kRomCheckSum2
				|| sum == kRomCheckSum3;
		}
		fclose(f);
	}
	return ok;
}

static void ReserveAllocAll(void)
{
	ReserveAllocOneBlock(&ROM, kROM_Size, 5, falseblnr);
	ReserveAllocOneBlock(&screencomparebuff, vMacScreenNumBytes, 5,
		trueblnr);
	EmulationReserveAlloc();
}

static blnr AllocMyMemory(void)
{
	ReserveAllocOffset = 0;
	ReserveAllocBigBlock = nullpr;
	ReserveAllocAll();
	ReserveAllocBigBlock = (ui3p)calloc(1, ReserveAllocOffset);
	if (NULL == ReserveAllocBigBlock) {
		return falseblnr;
	}
	ReserveAllocOffset = 0;
	ReserveAllocAll();
	return trueblnr;
}

int BlueGlueRun(const char *rom)
{
	InitKeyCodes();
	ScreenClearChanges();
	if (! AllocMyMemory()) {
		fprintf(stderr, "Blue: Mini vMac could not get its memory\n");
		return 0;
	}
	if (! LoadMacRom(rom)) {
		fprintf(stderr, "Blue: %s is not a Mac Plus ROM\n", rom);
		return 0;
	}
	Insert(0);
	if (! vSonyIsInserted(0)) {
		fprintf(stderr, "Blue: the disk could not be opened\n");
		return 0;
	}
	SpeedStopped = falseblnr;
	SetMacDate();
	RestartClock();
	ProgramMain();
	if (MyMouseButtonState) {
		MyMouseButtonSet(falseblnr);
	}
	return 1;
}

const uint8_t *BlueGlueRAM(uint32_t *size)
{
	*size = kRAM_Size;
	return RAM;
}

const uint8_t *BlueGlueROM(uint32_t *size)
{
	*size = kROM_Size;
	return ROM;
}

void BlueGlueForgetCursor(void)
{
	/* TheCrsr, in low memory: 32 bytes of picture and 32 of mask. */
	if (nullpr != RAM) {
		memset(RAM + 0x0844, 0, 64);
	}
}
