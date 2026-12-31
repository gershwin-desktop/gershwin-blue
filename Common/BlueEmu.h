/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The whole interface between Blue and an emulator built as one of its
 * backends.  The emulator's library provides these calls; Blue makes them in a
 * process of its own, which passes them on (BlueEmuClient.cpp and
 * BlueEmuHost.cpp).  All calls are safe from the main thread.
 * Coordinates are guest global pixels; pixels are 0xAARRGGBB.
 */

#ifndef BLUE_EMU_H
#define BLUE_EMU_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* One visible guest window.  Lists are front to back. */
typedef struct
{
  uint32_t address;      /* guest window record: stable identity */
  uint32_t layer;        /* owning application */
  int x, y, w, h;        /* bounds of the whole window, title bar included */
  int contentTop;        /* guest y where the content starts */
  int hilited;
  int floating;
  char title[256];       /* MacRoman */
} BlueEmuWindow;

/* A program running in the guest. */
enum { BlueEmuAppMax = 32, BlueEmuIconMax = 128 };
typedef struct
{
  uint64_t id;           /* its process serial number */
  char name[32];         /* MacRoman */
  int finder;            /* the Finder, which the Dock shows no icon for */
  /* Its partition, where its window records are. */
  uint32_t partition, partitionSize;
  char path[256];        /* MacRoman, from the volume's name; "" if unknown */
  /* The best icon it has: iconSize pixels square, 0 when there is none. */
  int iconSize;
  uint32_t icon[BlueEmuIconMax * BlueEmuIconMax];
} BlueEmuApp;

/* The pointer the guest wants shown. */
typedef struct
{
  uint32_t serial;       /* changes with the picture or the hot spot */
  int w, h, hotX, hotY;  /* w is 0 when there is none to show */
  uint32_t argb[32 * 32];
} BlueEmuCursor;

/* Starts the emulator for a .sheepvm folder on a thread of its own, once.
   Returns 0 when the thread could not be started. */
int BlueEmuStart(const char *vmdir);
/* 0 once Mac OS has shut down or the emulator has given up. */
int BlueEmuRunning(void);
int BlueEmuCrashed(void);

/* A frame is published about 30 times a second; the serial counts them.
   Lock, read, unlock: nothing returned outlives BlueEmuUnlock(). */
uint32_t BlueEmuSerial(void);
void BlueEmuLock(void);
void BlueEmuUnlock(void);
/* The whole guest screen, or NULL before there is one. */
const uint32_t *BlueEmuScreen(int *width, int *height);
int BlueEmuWindows(BlueEmuWindow *out, int max);
/* What one window looks like, w x h pixels, also where other guest windows
   cover it (as last seen there).  Alpha is 0 outside the window's shape.
   *version changes when the pixels do. */
const uint32_t *BlueEmuWindowPixels(uint32_t address, int *w, int *h,
                                    uint32_t *version);

/* Input. */
void BlueEmuMouseMove(int x, int y);
void BlueEmuMouseButton(int down);
void BlueEmuKey(int macKeyCode, int down);
/* Asks Mac OS to bring a window, and its application, to the front. */
void BlueEmuSelectWindow(uint32_t address, uint32_t layer);
/* Asks the Finder to open a file, named as a Mac path such as
   "Shared:ResEdit:ResEdit". */
void BlueEmuOpen(const char *macPath);

/* The guest's text clipboard: MacRoman, lines ending in CR. */
uint32_t BlueEmuClipboardSerial(void);          /* changes with each guest copy */
uint32_t BlueEmuClipboard(char *out, uint32_t max);   /* bytes written */
void BlueEmuSetClipboard(const char *text, uint32_t length);

/* Stops the guest from running (it uses no processor time), and resumes it. */
void BlueEmuSetPaused(int paused);

/* Copies guest memory; 0 when the range is not readable. */
int BlueEmuPeek(uint32_t address, void *out, uint32_t length);

/* Silences what the emulator plays from now on, or lets it be heard again.
   Blue's side and the emulator process do this themselves (BlueEmuHost.cpp),
   so an emulator's library does not define it and its table has NULL. */
void BlueEmuSetMuted(int muted) __attribute__((weak));

/* Optional: the programs running in the guest, leaving out those that only
   work in the background; bringing one to the front, and
   asking one to quit.  Backends without them have NULL in the table. */
int BlueEmuApps(BlueEmuApp *out, int max) __attribute__((weak));
void BlueEmuFrontApp(uint64_t id) __attribute__((weak));
void BlueEmuQuitApp(uint64_t id) __attribute__((weak));

/* Optional: guest memory that lies in one piece in the emulator, "host" being
   where "address" is, so that Blue can read it without asking the emulator.
   Gives the number of ranges, asked once the first frame is out. */
typedef struct
{
  uint32_t address, length;
  const void *host;
} BlueEmuRange;
int BlueEmuMemory(BlueEmuRange *out, int max) __attribute__((weak));

/* Optional: copies the guest's pointer into "out"; 0 when the guest has not
   said. */
int BlueEmuCursorImage(BlueEmuCursor *out) __attribute__((weak));

/* Optional: the whole clipboard, pictures and styles included, as a row of
   items: a four byte type, a length in the host's byte order, and that many
   bytes.  The types:
     'TEXT'  MacRoman, lines ending in CR
     'styl'  the guest's style scrap for it
     'Fnam'  the fonts 'styl' names: for each, the number it uses (two bytes,
             big endian) and its name (a length byte and the characters)
     'PICT'  a picture, host to guest
     'Pixl'  a picture, guest to host: width and height (four bytes each, host
             order), then one 0x00RRGGBB pixel after another, big endian
   BlueEmuClipboardSerial() changes with each guest copy. */
enum { BlueEmuScrapMax = 32 * 1024 * 1024 };
/* Bytes written; 0 when there is nothing or the emulator cannot. */
uint32_t BlueEmuScrap(uint8_t *out, uint32_t max) __attribute__((weak));
/* 0 when the emulator cannot: use BlueEmuSetClipboard() instead. */
int BlueEmuSetScrap(const uint8_t *data, uint32_t length) __attribute__((weak));

/* Optional: a web or mail link a program in the guest asked to have opened,
   in MacRoman as it gave it.  Each is given once; 0 when there is none. */
uint32_t BlueEmuLink(char *out, uint32_t max) __attribute__((weak));

/* Optional: opens a file, named as for BlueEmuOpen(), with a running
   program. */
void BlueEmuOpenIn(uint64_t id, const char *macPath) __attribute__((weak));

/* Optional: counts up while the guest's programs come for events, and stands
   still when the guest hangs; 0 until the guest is up. */
uint32_t BlueEmuHeartbeat(void) __attribute__((weak));

/* Optional: how many pixels each way the screen and window pictures have for
   each of the guest's, for an emulator that draws finer than the guest sees.
   Coordinates, the windows' among them, stay the guest's. */
int BlueEmuDensity(void) __attribute__((weak));

/* In Blue's own process only (BlueEmuClient.cpp): whether the guest has been
   playing sound or moving data lately, and ending the emulator at once. */
int BlueEmuBusy(void) __attribute__((weak));
void BlueEmuKill(void) __attribute__((weak));

/* The same calls as a table, which is how Blue reaches a backend: each one
   is a bundle of its own with an emulator of its own inside. */
typedef struct
{
  int (*Start)(const char *vmdir);
  int (*Running)(void);
  uint32_t (*Serial)(void);
  void (*Lock)(void);
  void (*Unlock)(void);
  const uint32_t *(*Screen)(int *width, int *height);
  int (*Windows)(BlueEmuWindow *out, int max);
  const uint32_t *(*WindowPixels)(uint32_t address, int *w, int *h, uint32_t *version);
  void (*MouseMove)(int x, int y);
  void (*MouseButton)(int down);
  void (*Key)(int macKeyCode, int down);
  void (*SelectWindow)(uint32_t address, uint32_t layer);
  void (*Open)(const char *macPath);
  uint32_t (*ClipboardSerial)(void);
  uint32_t (*Clipboard)(char *out, uint32_t max);
  void (*SetClipboard)(const char *text, uint32_t length);
  void (*SetPaused)(int paused);
  int (*Peek)(uint32_t address, void *out, uint32_t length);
  void (*SetMuted)(int muted);   /* may be NULL */
  int (*Apps)(BlueEmuApp *out, int max);   /* these three too */
  void (*FrontApp)(uint64_t id);
  void (*QuitApp)(uint64_t id);
  int (*CursorImage)(BlueEmuCursor *out);   /* may be NULL */
  void (*OpenIn)(uint64_t id, const char *macPath);   /* may be NULL */
  uint32_t (*Heartbeat)(void);              /* may be NULL */
  int (*Busy)(void);                        /* NULL in an emulator's table */
  void (*Kill)(void);                       /* NULL in an emulator's table */
  /* 1 when the emulator stopped because it failed rather than because the
     guest shut down; NULL with an emulator that cannot tell. */
  int (*Crashed)(void);
  uint32_t (*Scrap)(uint8_t *out, uint32_t max);   /* may be NULL */
  int (*SetScrap)(const uint8_t *data, uint32_t length);
  uint32_t (*Link)(char *out, uint32_t max);       /* may be NULL */
  int (*Density)(void);                            /* may be NULL: 1 */
} BlueEmuAPI;

/* What an emulator library exports. */
const BlueEmuAPI *BlueEmuGetAPI(void);

#ifdef __cplusplus
}
#endif

#endif
