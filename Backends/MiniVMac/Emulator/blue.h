/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * What the two halves of Blue's Mini vMac library tell each other: glue.c is
 * Mini vMac's "operating system glue", host.cpp is the side facing Blue.
 */

#ifndef BLUE_MINIVMAC_H
#define BLUE_MINIVMAC_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The Mac's screen, set before the emulator starts. */
extern int BlueScreenWidth, BlueScreenHeight;

/* Input waiting for the guest. */
enum { BlueInputMove = 1, BlueInputButton, BlueInputKey };
typedef struct
{
  int kind;
  int x, y;             /* a move; x is the key code of a key */
  int down;
} BlueInput;

/* glue.c, called on the thread running the emulator. */
int BlueGlueRun(const char *rom);       /* returns when the guest is off */
/* The guest's memory, and how much of each there is. */
const uint8_t *BlueGlueRAM(uint32_t *size);
const uint8_t *BlueGlueROM(uint32_t *size);
void BlueGlueForgetCursor(void);        /* the Mac draws no pointer */

/* host.cpp, called by glue.c on the emulator's thread. */
void BlueHostTick(void);                        /* 60 times a second */
int BlueHostInput(BlueInput *out);              /* 0 when there is none */
void BlueHostFrame(const uint8_t *bits);        /* one bit a pixel, 1 black */
void BlueHostPausePoint(void);
void BlueHostSound(const uint8_t *samples, int n);      /* 22255 Hz mono */

/* Drive 0 is the disk the Mac starts from, the others take disks from Blue. */
int BlueHostDrives(void);
/* 0 when the drive is empty, 1 for a disk that can be written, 2 if not. */
int BlueHostDriveOpen(int drive);
int BlueHostDriveGone(int drive);       /* Blue has taken the disk out */
void BlueHostDriveClose(int drive, int ejected);
uint32_t BlueHostDriveSize(int drive);
uint32_t BlueHostDriveTransfer(int drive, int write, void *buffer,
                               uint32_t offset, uint32_t length);

#ifdef __cplusplus
}
#endif

#endif
