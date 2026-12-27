/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>
#include "BlueEmu.h"

/* For -booted: a desktop is there once its screen has stopped changing. */
typedef struct
{
  uint32_t sum;
  NSTimeInterval since;
} BlueQuiet;

/* How long the guest's screen has stayed as it is, as far as the calls, one
   after another while it starts, have seen. */
static inline NSTimeInterval BlueScreenQuiet(const BlueEmuAPI *emu,
                                             BlueQuiet *quiet)
{
  NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
  uint32_t sum = 0;
  int width = 0, height = 0;

  emu->Lock();
  const uint32_t *screen = emu->Screen(&width, &height);
  for (int i = 0; screen != NULL && i < width * height; i += 101)
    {
      sum = sum * 31 + screen[i];
    }
  emu->Unlock();
  if (sum != quiet->sum || quiet->since == 0)
    {
      quiet->sum = sum;
      quiet->since = now;
    }
  return now - quiet->since;
}
