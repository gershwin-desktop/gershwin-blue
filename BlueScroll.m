/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueScroll.h"
#import "BlueGuest.h"
#import "BlueBackends.h"

#include <unistd.h>

/* The WindowRecord's list of controls, and a ControlRecord's fields. */
enum { WRControls = 0x8c, CRNext = 0, CRRect = 8, CRVisible = 16,
       CRHilite = 17, CRMin = 20, CRMax = 22 };

static uint32_t Deref(uint32_t handle)
{
  handle &= 0x7fffffff;
  return handle ? BlueGuestRead(handle, 4) & 0x7fffffff : 0;
}

static int Short(uint32_t address)
{
  return (int16_t)BlueGuestRead(address, 2);
}

/*
 * A scroll bar is a control much longer than wide with somewhere to go.  Of
 * those, the one beside the pointer: a window may have several panes.
 */
static BOOL FindBar(uint32_t window, NSRect content, NSPoint pointer,
                    BOOL sideways, NSRect *bar)
{
  uint32_t control = Deref(BlueGuestRead(window + WRControls, 4));
  CGFloat best = CGFLOAT_MAX;

  for (int i = 0; control != 0 && i < 100; i++)
    {
      int top = Short(control + CRRect), left = Short(control + CRRect + 2);
      int bottom = Short(control + CRRect + 4), right = Short(control + CRRect + 6);
      int thick = sideways ? bottom - top : right - left;
      int length = sideways ? right - left : bottom - top;

      if (BlueGuestRead(control + CRVisible, 1) != 0
          && BlueGuestRead(control + CRHilite, 1) != 255
          && thick >= 11 && thick <= 17 && length >= 3 * thick
          && Short(control + CRMax) > Short(control + CRMin))
        {
          NSRect r = NSMakeRect(NSMinX(content) + left, NSMinY(content) + top,
                                right - left, bottom - top);
          /* How far the pointer is from the pane the bar belongs to, which
             is above it or to its left. */
          CGFloat along = sideways
            ? MAX(MAX(NSMinX(r) - pointer.x, pointer.x - NSMaxX(r)), 0)
            : MAX(MAX(NSMinY(r) - pointer.y, pointer.y - NSMaxY(r)), 0);
          CGFloat across = sideways ? NSMaxY(r) - pointer.y
                                    : NSMaxX(r) - pointer.x;
          CGFloat far = along * 1000 + (across < 0 ? 500 - across : across);

          if (far < best)
            {
              best = far;
              *bar = r;
            }
        }
      control = Deref(BlueGuestRead(control + CRNext, 4));
    }
  return best < CGFLOAT_MAX;
}

BOOL BlueScroll(uint32_t window, NSRect content, NSPoint pointer,
                BOOL sideways, int lines)
{
  NSRect bar;

  if (lines == 0 || !FindBar(window, content, pointer, sideways, &bar))
    {
      return NO;
    }

  CGFloat half = floor((sideways ? NSHeight(bar) : NSWidth(bar)) / 2);
  NSPoint arrow = NSMakePoint(NSMinX(bar) + half, NSMinY(bar) + half);

  if (lines < 0)
    {
      arrow = NSMakePoint(NSMaxX(bar) - half - 1, NSMaxY(bar) - half - 1);
      if (sideways)
        {
          arrow.y = NSMinY(bar) + half;
        }
      else
        {
          arrow.x = NSMinX(bar) + half;
        }
    }
  blueEmu->MouseMove(arrow.x, arrow.y);
  usleep(30000);
  for (int i = 0; i < abs(lines); i++)
    {
      blueEmu->MouseButton(1);
      usleep(30000);
      blueEmu->MouseButton(0);
      /* Longer than a double click would matter to an arrow. */
      usleep(30000);
    }
  blueEmu->MouseMove(pointer.x, pointer.y);
  return YES;
}
