/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueGuestMenus.h"
#import "BlueGuest.h"
#import "BlueBackends.h"

#include <unistd.h>

/* Item command code of an item with a submenu, whose id is in its mark. */
#define HMENU_CMD 0x1b
/* The most bytes of one menu read, and how deep submenus are followed. */
#define MENU_SIZE 4096
#define MENU_DEPTH 5

/* Low memory: the MenuList handle, the item the standard menu definition
   last saw under the mouse, and the Menu Manager's record of open menus. */
#define MENU_LIST 0x0a1c
#define MENU_DISABLE 0x0b54
#define MENU_SAVE 0x0b5c
/* The running process's name, and the Application menu, in which the front
   process has a check mark. */
#define CUR_AP_NAME 0x0910
#define APPLICATION_MENU -16489
#define CHECK_MARK 0x12
/* Low memory: the mouse button (top bit set when up), the keys held, and the
   menu bar's height, 0 while an application hides it. */
#define MB_STATE 0x0172
#define KEY_MAP 0x0174
#define MBAR_HEIGHT 0x0baa
/* A window record's kind, after its port, and that of dialogs and alerts. */
#define WINDOW_KIND 108
#define DIALOG_KIND 2
#define MAC_COMMAND 0x37
/* The key beside the 1 on a European keyboard: it types a section sign, which
   no menu has.  Not a function key, which some systems answer with a dialog. */
#define MAC_SECTION 0x0a
/* Longer than a double click, so that typing and clicking go on undisturbed. */
#define REST 0.7
/* That record: a header, whose first word is the offset of the deepest open
   menu's entry, then an entry per open menu: its rectangle first, its menu
   handle at 16. */
#define SAVE_ENTRY 28

/* Where the block behind a handle is. */
static uint32_t Deref(uint32_t handle)
{
  handle &= 0x7fffffff;
  return handle ? BlueGuestRead(handle, 4) & 0x7fffffff : 0;
}

static NSString *MacString(const uint8_t *p, unsigned length)
{
  NSString *s = [[NSString alloc] initWithBytes: p length: length
                                       encoding: NSMacOSRomanStringEncoding];

  /* The Apple menu's own items start with NULs. */
  return [s stringByReplacingOccurrencesOfString: [NSString stringWithFormat: @"%C", (unichar)0]
                                      withString: @""] ?: @"?";
}

static NSData *ReadMenu(uint32_t info)
{
  NSData *d = BlueGuestPeek(info, MENU_SIZE);

  return d ?: BlueGuestPeek(info, 256);
}

/*
 * A menu record as a dictionary.  "all" maps the id of every menu in the
 * MenuList to its record; "outer" are the menus this one hangs from.
 */
static NSMutableDictionary *ParseMenu(NSData *d, NSDictionary *all, NSSet *outer)
{
  const uint8_t *p = [d bytes];
  NSUInteger length = [d length];
  NSMutableArray *items = [NSMutableArray array];
  uint32_t flags;
  NSUInteger i;
  int menuID;

  if (length < 16 || p[14] > 63 || 15 + p[14] >= length)
    {
      return nil;
    }
  menuID = (int16_t)((p[0] << 8) | p[1]);
  flags = ((uint32_t)p[10] << 24) | (p[11] << 16) | (p[12] << 8) | p[13];
  outer = [outer setByAddingObject: @(menuID)];
  for (i = 15 + p[14]; i < length && p[i] != 0 && i + p[i] + 5 <= length; i += p[i] + 5)
    {
      const uint8_t *tail = p + i + 1 + p[i];
      unsigned n = [items count] + 1;
      BOOL on = (flags & 1) != 0 && (n > 31 || (flags & (1u << n)) != 0);
      uint8_t cmd = tail[1];
      /* Command codes below 0x20 mean submenu, script and the like. */
      NSString *key = cmd > 0x20 && cmd < 0x7f
        ? [NSString stringWithFormat: @"%c", tolower(cmd)] : @"";
      NSMutableDictionary *item = [@{ @"title": MacString(p + i + 1, p[i]),
                                      @"enabled": @(on), @"key": key } mutableCopy];

      if (cmd != HMENU_CMD && tail[2] == CHECK_MARK)
        {
          [item setObject: @YES forKey: @"checked"];
        }

      if (cmd == HMENU_CMD)
        {
          NSNumber *sub = @((int)tail[2]);
          NSDictionary *menu = nil;

          if ([all objectForKey: sub] && ![outer containsObject: sub]
              && [outer count] < MENU_DEPTH)
            {
              menu = ParseMenu([all objectForKey: sub], all, outer);
            }
          if (menu)
            {
              [item setObject: menu forKey: @"submenu"];
            }
          else
            {
              /* The application puts it in only while the menu is open. */
              [item setObject: @NO forKey: @"enabled"];
            }
        }
      [items addObject: item];
    }
  /* System 7 gives the help menu an icon (a 1 and its handle) for a title. */
  NSString *title = menuID == -16490 && p[14] == 5 && p[15] == 1
    ? @"Help" : MacString(p + 15, p[14]);

  return [@{ @"id": @(menuID), @"title": title,
             @"enabled": @((flags & 1) != 0), @"items": items,
             @"width": @((int16_t)((p[2] << 8) | p[3])),
             @"height": @((int16_t)((p[4] << 8) | p[5])) } mutableCopy];
}

/* The name of the running process. */
static NSString *RunningName(void)
{
  NSData *d = BlueGuestPeek(CUR_AP_NAME, 32);
  const uint8_t *p = [d bytes];

  return [d length] == 32 && p[0] < 32 ? MacString(p + 1, p[0]) : nil;
}

/* The front process's name, from the Application menu among "menus". */
NSString *BlueGuestFrontName(NSArray *menus)
{
  for (NSDictionary *menu in menus)
    {
      if ([[menu objectForKey: @"id"] intValue] == APPLICATION_MENU)
        {
          for (NSDictionary *item in [menu objectForKey: @"items"])
            {
              if ([[item objectForKey: @"checked"] boolValue])
                {
                  return [item objectForKey: @"title"];
                }
            }
        }
    }
  return nil;
}

NSString *BlueGuestAppName(NSArray *menus)
{
  NSString *name = BlueGuestFrontName(menus) ?: RunningName();

  return [name length] > 0 ? name : nil;
}

/*
 * The MenuList: a word giving the offset of the last menu of the menu bar, two
 * more words, then a handle and left edge per menu.  Submenus follow: a word
 * giving the offset of the last one, a handle of saved bits, then a handle
 * and a reserved word per submenu.  (Inside Macintosh: Macintosh Toolbox
 * Essentials, "The Menu List".)
 */
static NSArray *ReadMenuList(uint32_t handle)
{
  uint32_t list = Deref(handle);
  unsigned last = list ? BlueGuestRead(list, 2) : 0;
  NSMutableDictionary *all = [NSMutableDictionary dictionary];
  NSMutableArray *bar = [NSMutableArray array];
  NSMutableArray *menus = [NSMutableArray array];
  unsigned subs, lastSub;

  if (last == 0 || last > 6 * 32)
    {
      return nil;
    }
  subs = last + 6;
  lastSub = list ? BlueGuestRead(list + subs, 2) : 0;
  if (lastSub > 6 * 255)
    {
      lastSub = 0;
    }
  for (unsigned off = 6; off <= subs + lastSub; off += 6)
    {
      if (off == subs)
        {
          continue;   /* The submenus' own header. */
        }

      uint32_t info = Deref(BlueGuestRead(list + off, 4));
      NSData *d = info ? ReadMenu(info) : nil;

      if ([d length] < 16)
        {
          continue;
        }
      const uint8_t *p = [d bytes];
      [all setObject: d forKey: @((int16_t)((p[0] << 8) | p[1]))];
      if (off <= last)
        {
          [bar addObject: @[ d, @((int16_t)BlueGuestRead(list + off + 4, 2)) ]];
        }
    }
  for (NSArray *entry in bar)
    {
      NSMutableDictionary *menu = ParseMenu([entry objectAtIndex: 0], all, [NSSet set]);

      if (menu)
        {
          [menu setObject: [entry objectAtIndex: 1] forKey: @"left"];
          [menus addObject: menu];
        }
    }
  return menus;
}

/*
 * Mac OS switches low memory, the MenuList handle with it, as it gives each
 * process time, and an idle Mac mostly rests in a background process without
 * menus.  So the handle of each process seen with menus is remembered, and the
 * front process's list is read through it.
 */
NSArray *BlueGuestReadMenus(void)
{
  static NSMutableDictionary *handles;
  static uint32_t latest;
  NSString *running = RunningName();
  uint32_t handle = BlueGuestRead(MENU_LIST, 4);
  NSArray *menus = ReadMenuList(handle);
  NSString *front;

  if (handles == nil)
    {
      handles = [NSMutableDictionary dictionary];
    }
  if ([menus count] > 0 && running && [running isEqualToString: RunningName()])
    {
      [handles setObject: @(handle) forKey: running];
      latest = handle;
      front = BlueGuestFrontName(menus);
      if (front == nil || [front isEqualToString: running])
        {
          return menus;
        }
    }
  else
    {
      front = latest ? BlueGuestFrontName(ReadMenuList(latest)) : nil;
    }
  handle = front ? [[handles objectForKey: front] unsignedIntValue] : 0;
  menus = handle ? ReadMenuList(handle) : nil;
  /* Not a list that has since been freed. */
  return [BlueGuestFrontName(menus) isEqualToString: front] ? menus : nil;
}

/*
 * Before System 4.1 the Menu Manager keeps no record of the open menu (MenuSave
 * holds -1) and reports no item in MenuDisable, so both are worked out: a title
 * is shown black while its menu is open, and the menu hangs below it.
 */
BOOL BlueGuestOldMenus(void)
{
  return BlueGuestRead(MENU_SAVE, 4) == 0xffffffff;
}

static BOOL BlackPixel(int x, int y)
{
  NSBitmapImageRep *rep = BlueGuestCrop(NSMakeRect(x, y, 1, 1));
  const uint8_t *p = [rep bitmapData];

  return p != NULL && p[0] < 8 && p[1] < 8 && p[2] < 8;
}

/* Where the menu definition draws "menu", border and shadow included. */
static NSRect OldMenuRect(NSDictionary *menu)
{
  int width = [[menu objectForKey: @"width"] intValue];
  int height = [[menu objectForKey: @"height"] intValue];
  int screenWidth = 0, screenHeight = 0, left;

  blueEmu->Lock();
  blueEmu->Screen(&screenWidth, &screenHeight);
  blueEmu->Unlock();
  left = MIN([[menu objectForKey: @"left"] intValue] - 1,
             screenWidth - width - 3);
  return NSMakeRect(left, 20, width + 3, height + 2);
}

NSRect BlueGuestOldOpenMenu(void)
{
  for (NSDictionary *menu in BlueGuestReadMenus())
    {
      if (BlackPixel([[menu objectForKey: @"left"] intValue], 2))
        {
          return OldMenuRect(menu);
        }
    }
  return NSZeroRect;
}

static void WaitForMenusToClose(void);

/* Old menus have no submenus, and their items are all of one height. */
static BOOL ChooseOldItem(int left, NSArray *path)
{
  int menuID = [[[path firstObject] objectAtIndex: 0] intValue];
  int item = [[[path firstObject] objectAtIndex: 1] intValue];
  BOOL ok = NO;

  for (NSDictionary *menu in BlueGuestReadMenus())
    {
      if ([[menu objectForKey: @"id"] intValue] == menuID
          && item >= 1 && item <= (int)[[menu objectForKey: @"items"] count])
        {
          NSRect r = OldMenuRect(menu);
          int each = [[menu objectForKey: @"height"] intValue]
            / [[menu objectForKey: @"items"] count];
          int y = 20 + (item - 1) * each + each / 2;

          BlueGuestPress(left + 14, 10);
          usleep(200000);
          blueEmu->MouseMove(NSMinX(r) + 4, y);
          usleep(200000);
          /* Only an item that can be chosen turns black. */
          ok = BlackPixel(NSMinX(r) + 4, y);
          if (!ok)
            {
              blueEmu->MouseMove(1000, 700);
              usleep(100000);
            }
          blueEmu->MouseButton(0);
          WaitForMenusToClose();
          break;
        }
    }
  return ok;
}

static NSTimeInterval staleSince;

void BlueGuestMenusStale(void)
{
  staleSince = [NSDate timeIntervalSinceReferenceDate];
}

/* Whether the user holds the button or a key in the Mac.  Caps Lock, held for
   as long as it is on, does not count. */
static BOOL InputHeld(void)
{
  NSData *d = BlueGuestPeek(KEY_MAP, 16);
  const uint8_t *keys = [d bytes];

  if ([d length] != 16 || (BlueGuestRead(MB_STATE, 1) & 0x80) == 0)
    {
      return YES;
    }
  for (int i = 0; i < 16; i++)
    {
      if ((i == 7 ? keys[i] & ~0x02 : keys[i]) != 0)
        {
          return YES;
        }
    }
  return NO;
}

/* A dialog would put a Command key into its text field, or beep at it. */
static BOOL DialogInFront(void)
{
  BlueEmuWindow list[16];
  int count = blueEmu->Windows(list, 16);

  for (int i = 0; i < count; i++)
    {
      if (!list[i].floating)
        {
          return BlueGuestRead(list[i].address + WINDOW_KIND, 2) == DIALOG_KIND;
        }
    }
  return NO;
}

/*
 * An application brings its menus up to date before it looks up a Command key,
 * so one that matches no item does that and nothing else.
 */
void BlueGuestRefreshMenus(void)
{
  if (staleSince == 0
      || [NSDate timeIntervalSinceReferenceDate] - staleSince < REST
      || InputHeld() || DialogInFront())
    {
      return;
    }
  staleSince = 0;
  if (BlueGuestRead(MBAR_HEIGHT, 2) == 0)
    {
      return;
    }
  blueEmu->Key(MAC_COMMAND, 1);
  blueEmu->Key(MAC_SECTION, 1);
  blueEmu->Key(MAC_SECTION, 0);
  blueEmu->Key(MAC_COMMAND, 0);
}

/* The entry of the open menu at a depth (0: the one in the menu bar), once it
   is open and has that id; 0 if it does not open. */
static uint32_t WaitForMenu(unsigned depth, int menuID)
{
  for (int tries = 0; tries < 60; tries++)
    {
      uint32_t save = Deref(BlueGuestRead(MENU_SAVE, 4));
      unsigned offset = SAVE_ENTRY * (depth + 1);

      if (save && BlueGuestRead(save, 2) >= offset)
        {
          uint32_t info = Deref(BlueGuestRead(save + offset + 16, 4));

          if (info && (int16_t)BlueGuestRead(info, 2) == menuID)
            {
              return save + offset;
            }
        }
      usleep(25000);
    }
  return 0;
}

/* Whether the menu definition reports the wanted item.  Asked twice, as the
   value may be left from before the mouse moved here. */
static BOOL Reports(uint32_t want)
{
  if (BlueGuestRead(MENU_DISABLE, 4) != want)
    {
      return NO;
    }
  usleep(70000);
  return BlueGuestRead(MENU_DISABLE, 4) == want;
}

/* Moves down an open menu until the menu definition reports the wanted item. */
static BOOL PointAt(uint32_t entry, uint32_t want, int *y)
{
  int top = (int16_t)BlueGuestRead(entry, 2), left = (int16_t)BlueGuestRead(entry + 2, 2);
  int bottom = (int16_t)BlueGuestRead(entry + 4, 2), right = (int16_t)BlueGuestRead(entry + 6, 2);
  int x = (left + right) / 2;

  /* Into the menu level with where the mouse was, so that a submenu stays. */
  if (*y > top && *y < bottom)
    {
      blueEmu->MouseMove(x, *y);
      usleep(50000);
    }
  for (*y = top + 4; *y < bottom; *y += 5)
    {
      blueEmu->MouseMove(x, *y);
      usleep(30000);
      if (Reports(want))
        {
          return YES;
        }
    }
  /* A menu too long for the screen scrolls while the mouse is at its end. */
  *y = bottom - 6;
  for (int tries = 0; tries < 100; tries++)
    {
      blueEmu->MouseMove(x + (tries & 1), *y);
      usleep(30000);
      if (Reports(want))
        {
          return YES;
        }
    }
  return NO;
}

/*
 * Returns once the guest has put back what its menus covered, so that no
 * picture of its windows is taken with a menu in it: it flashes the chosen
 * item first.  The caller blocks the main thread, which holds the pictures.
 */
static void WaitForMenusToClose(void)
{
  uint32_t serial;

  for (int tries = 0; tries < 80; tries++)
    {
      uint32_t save = Deref(BlueGuestRead(MENU_SAVE, 4));

      if (save == 0 || BlueGuestRead(save, 2) == 0)
        {
          break;
        }
      usleep(25000);
    }
  /* And for frames drawn since. */
  serial = blueEmu->Serial();
  for (int tries = 0; tries < 20 && blueEmu->Serial() - serial < 3; tries++)
    {
      usleep(25000);
    }
}

/*
 * Choose an item as a person would: press on the title, move down the menu
 * until the standard menu definition reports the wanted item in MenuDisable,
 * go on into its submenu if the path does, release.
 */
BOOL BlueGuestChooseItem(int left, NSArray *path)
{
  BOOL ok = [path count] > 0;
  int y = 0;

  if (ok && BlueGuestOldMenus())
    {
      return ChooseOldItem(left, path);
    }
  BlueGuestPress(left + 14, 10);
  for (unsigned depth = 0; ok && depth < [path count]; depth++)
    {
      int menuID = [[[path objectAtIndex: depth] objectAtIndex: 0] intValue];
      int item = [[[path objectAtIndex: depth] objectAtIndex: 1] intValue];
      uint32_t want = ((uint32_t)(uint16_t)menuID << 16) | (uint16_t)item;
      uint32_t entry = WaitForMenu(depth, menuID);

      ok = entry != 0 && PointAt(entry, want, &y);
    }
  if (!ok)
    {
      /* Releasing away from every menu chooses nothing. */
      blueEmu->MouseMove(1000, 700);
      usleep(100000);
    }
  blueEmu->MouseButton(0);
  WaitForMenusToClose();
  return ok;
}
