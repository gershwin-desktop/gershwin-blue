/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Typing on a host layout that is not the guest's.  The guest's systems use
 * the US layout, which can type every character of its character set, so what
 * a key types on the host is typed in the guest with that layout's keys.
 */

#ifndef BLUE_TYPING_H
#define BLUE_TYPING_H

#include <stdbool.h>
#include <stdint.h>

/* The keys that type "c" on the guest's US layout: a dead key to tap first
   (-1 for none, with Option), then a key with its modifiers.  false when the
   character cannot be typed. */
typedef struct
{
  int dead;
  int code;
  bool shift, option;
} BlueStroke;

bool BlueStrokeFor(uint32_t c, BlueStroke *stroke);

#endif
