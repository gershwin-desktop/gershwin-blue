/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueGuestMenus.h"
#import "BlueGuest.h"

#include <unistd.h>

/*
 * The front process's menus, from the Menu Manager's MenuList handle
 * (low memory 0xA1C).  Each entry: id, left edge, title, enabled, items.
 */
NSArray *BlueGuestReadMenus(void)
{
  uint32_t list = BlueGuestRead(BlueGuestRead(0x0a1c, 4) & 0x7fffffff, 4) & 0x7fffffff;
  unsigned last = list ? BlueGuestRead(list, 2) : 0;
  NSMutableArray *menus = [NSMutableArray array];

  if (last > 6 * 32)
    {
      return nil;
    }
  for (unsigned off = 6; off <= last; off += 6)
    {
      uint32_t info = BlueGuestRead(BlueGuestRead(list + off, 4) & 0x7fffffff, 4) & 0x7fffffff;
      int left = (int16_t)BlueGuestRead(list + off + 4, 2);
      NSData *d = info ? BlueGuestPeek(info, 1024) : nil;
      const uint8_t *p = [d bytes];
      NSMutableArray *items = [NSMutableArray array];
      NSString *title;
      uint32_t flags;
      unsigned i;

      if (d == nil || p[14] > 63)
        {
          continue;
        }
      flags = ((uint32_t)p[10] << 24) | (p[11] << 16) | (p[12] << 8) | p[13];
      title = [[NSString alloc] initWithBytes: p + 15 length: p[14]
                                     encoding: NSMacOSRomanStringEncoding];
      for (i = 15 + p[14]; i < 1000 && p[i] != 0 && i + p[i] + 5 < 1024; i += p[i] + 5)
        {
          const uint8_t *tail = p + i + 1 + p[i];
          unsigned n = [items count] + 1;
          NSString *text = [[NSString alloc] initWithBytes: p + i + 1 length: p[i]
                                                  encoding: NSMacOSRomanStringEncoding];
          BOOL on = n > 31 || (flags & (1u << n)) != 0;
          /* Command codes below 0x20 mean submenu, script and the like. */
          NSString *key = tail[1] > 0x20 && tail[1] < 0x7f
            ? [NSString stringWithFormat: @"%c", tolower(tail[1])] : @"";

          [items addObject: @{ @"title": text ?: @"?", @"enabled": @(on), @"key": key }];
        }
      [menus addObject: @{ @"id": @((int16_t)((p[0] << 8) | p[1])), @"left": @(left),
                           @"title": title ?: @"?", @"enabled": @((flags & 1) != 0),
                           @"items": items }];
    }
  return menus;
}

/*
 * Choose an item as a person would: press on the title, move down the menu
 * until the standard menu definition reports the wanted item in MenuDisable
 * (low memory 0xB54), release.
 */
BOOL BlueGuestChooseItem(int menuID, int left, int item)
{
  uint32_t want = ((uint32_t)(uint16_t)menuID << 16) | (uint16_t)item;
  int x = left + 14;

  BlueGuestMouse(x, 10);
  usleep(100000);
  BlueGuestCommand(@"down");
  usleep(300000);
  for (int y = 24; y < 700; y += 6)
    {
      BlueGuestMouse(x + 6, y);
      usleep(30000);
      if (BlueGuestRead(0x0b54, 4) == want)
        {
          BlueGuestCommand(@"up");
          return YES;
        }
    }
  BlueGuestMouse(1000, 700);
  BlueGuestCommand(@"up");
  return NO;
}
