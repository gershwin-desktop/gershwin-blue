/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/* The few settings Blue's Basilisk II drivers ask for, which this backend
   builds against MacPhoenix (see emulator.cpp). */

#ifndef BLUE_PREFS_H
#define BLUE_PREFS_H

extern const char *PrefsFindString(const char *name, int index = 0);
extern bool PrefsFindBool(const char *name);
extern int PrefsFindInt32(const char *name);

#endif
