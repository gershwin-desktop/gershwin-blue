/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The backend for the oldest 68k systems, around Mini vMac as a Mac Plus. */

#import "BlueBackend.h"
#import "BlueQuiet.h"

#include <string.h>
#include "BlueMacName.h"
#include "BlueSharedVolume.h"

/* Where Infinite Mac keeps them, pinned to what Blue was tried with. */
#define INFINITE_MAC @"https://raw.githubusercontent.com/mihaip/" \
  @"infinite-mac/176bc6cf402a937a32606e3d37883fcfe68fde34/"
static NSString * const RomURL = INFINITE_MAC @"src/Data/Mac-Plus.rom";
static NSString * const DiskURL = INFINITE_MAC @"Images/System%206.0.8%20HD.dsk";

/* Mac key codes. */
enum { CommandKey = 55, QKey = 12, OKey = 31 };

/* Low memory. */
enum { CurApName = 0x0910, MenuList = 0x0a1c };

@interface MiniVMacBackend : NSObject <BlueBackend>
@end

@implementation MiniVMacBackend
{
  const BlueEmuAPI *emu;
  NSDate *finderSince;
  BlueQuiet screenQuiet;
  BOOL up;
  NSString *volume;             /* the shared folder as a disk */
}

- (instancetype) init
{
  if ((self = [super init]))
    {
      emu = BlueEmuGetAPI();
    }
  return self;
}

- (NSString *) name
{
  return @"MiniVMac";
}

- (const BlueEmuAPI *) emulator
{
  return emu;
}

- (NSArray *) downloads
{
  return @[
    @{ @"file": @"Mac Plus ROM", @"what": @"Mac Plus ROM", @"url": RomURL,
       @"sha256":
         @"dd908e2b65772a6b1f0c859c24e9a0d3dcde17b1c6a24f4abd8955846d7895e7",
       @"size": @131072 },
    @{ @"file": @"System 6.0.8.dsk", @"what": @"System 6 disk", @"url": DiskURL,
       @"sha256":
         @"c8087de9c410360625ed1d3ca6f9f3b019af6ab469f422cf6a127fed84f0324e",
       @"size": @31457280 } ];
}

- (NSString *) downloadQuestion
{
  return @"It needs a Mac Plus ROM and a System 6 disk, which are not on "
    @"this computer. Blue can download them from Infinite Mac "
    @"(about 30 MB).";
}

- (BOOL) readsMFS
{
  return YES;
}

- (BOOL) hasDrives
{
  return YES;
}

/* The full one is too much for System 6: its Finder reads every folder of a
   disk this large before showing it. */
- (NSString *) infiniteHD
{
  return @"Infinite HD6";
}

- (NSString *) startInFolder: (NSString *)folder shared: (NSString *)shared
                      drives: (NSArray *)drives screen: (NSSize)screen
{
  NSString *vm = [folder stringByAppendingPathComponent: @"vm"];

  [[NSFileManager defaultManager] createDirectoryAtPath: vm
    withIntermediateDirectories: YES attributes: nil error: NULL];
  NSString *prefs = [NSString stringWithFormat:
    @"rom %@\nscreen %d %d\ndisk %@\n",
    [folder stringByAppendingPathComponent: @"Mac Plus ROM"],
    (int)screen.width, (int)screen.height,
    [folder stringByAppendingPathComponent: @"System 6.0.8.dsk"]];
  /* This Mac cannot see a folder of this computer, so it gets what is in the
     shared one as a second disk.  What a run that did not end well left on it
     is brought back first. */
  volume = [folder stringByAppendingPathComponent: @"Shared.hfs"];
  [self bringBack];
  char name[BlueMacNameSize];
  BlueMacName([[shared lastPathComponent] fileSystemRepresentation], name);
  int left = BlueSharedVolumeCreate([shared fileSystemRepresentation],
    [volume fileSystemRepresentation], name, 64 << 20);
  if (left < 0)
    {
      NSLog(@"Blue: %@ could not be shared with the guest", shared);
    }
  else
    {
      if (left > 0)
        {
          NSLog(@"Blue: %d items of %@ are not shared with the guest",
                left, shared);
        }
      prefs = [prefs stringByAppendingFormat: @"shared %@\n", volume];
    }
  for (NSString *drive in drives)
    {
      prefs = [prefs stringByAppendingFormat: @"disk %@\n", drive];
    }
  if (![prefs writeToFile: [vm stringByAppendingPathComponent: @"prefs"]
               atomically: YES encoding: NSUTF8StringEncoding error: NULL])
    {
      return @"Blue could not write the emulator's settings.";
    }
  if (!emu->Start([vm fileSystemRepresentation]))
    {
      return @"The emulator could not be started.";
    }
  return nil;
}

/* Takes what the guest changed on its copy of the shared folder back to it. */
- (void) bringBack
{
  BlueSharedResult result;
  NSString *trash = [NSHomeDirectory() stringByAppendingPathComponent: @".Trash"];
  int ok = BlueSharedVolumeCopyBack([volume fileSystemRepresentation],
    [trash fileSystemRepresentation], &result);

  if (result.copied || result.removed || result.conflicts)
    {
      NSLog(@"Blue: from the guest, %d files changed, %d of them beside one "
            @"changed here, and %d moved to the Trash", result.copied,
            result.conflicts, result.removed);
    }
  if (!ok)
    {
      NSLog(@"Blue: not all of the guest's changes could be brought back; "
            @"they are kept in %@", [volume stringByDeletingLastPathComponent]);
    }
}

/* A big-endian number in guest memory; 0 when it cannot be read.  The top
   byte of an address may hold flags, which the emulator leaves out. */
- (uint32_t) read: (uint32_t)address length: (unsigned)length
{
  uint8_t p[4] = { 0 };
  uint32_t v = 0;

  if (!emu->Peek(address, p, length))
    {
      return 0;
    }
  for (unsigned i = 0; i < length; i++)
    {
      v = (v << 8) | p[i];
    }
  return v;
}

/* The left edge and height of the menu of this name, NO when the program in
   front has none. */
- (BOOL) menu: (const char *)title left: (int *)left height: (int *)height
{
  uint32_t list = [self read: [self read: MenuList length: 4] length: 4];
  unsigned last = [self read: list length: 2];
  size_t length = strlen(title);

  for (unsigned at = 6; list != 0 && at <= last && at <= 6 * 32; at += 6)
    {
      uint32_t menu = [self read: [self read: list + at length: 4] length: 4];
      char name[32] = { 0 };

      if (length < sizeof(name) - 1 && emu->Peek(menu + 14, name, length + 1)
          && name[0] == (char)length && memcmp(name + 1, title, length) == 0)
        {
          *left = [self read: list + at + 4 length: 2];
          *height = [self read: menu + 4 length: 2];
          return YES;
        }
    }
  return NO;
}

- (void) command: (int)key
{
  emu->Key(CommandKey, 1);
  emu->Key(key, 1);
  [NSThread sleepForTimeInterval: 0.2];
  emu->Key(key, 0);
  emu->Key(CommandKey, 0);
}

- (BOOL) booted
{
  if (finderSince == nil)
    {
      char name[8] = { 0 };
      int left, height;

      if (emu->Peek(CurApName, name, sizeof(name))
          && memcmp(name, "\006Finder", 7) == 0
          && [self menu: "Special" left: &left height: &height])
        {
          finderSince = [NSDate date];
        }
    }
  NSTimeInterval quiet = BlueScreenQuiet(emu, &screenQuiet);
  NSTimeInterval finder = finderSince != nil
    ? -[finderSince timeIntervalSinceNow] : 0;

  if (!up && ((finder >= 1 && quiet >= 1) || finder > 3))
    {
      up = YES;
      /* The desktop and its icons are not shown, so with no window there is
         nothing to start from: open the startup disk, which the Finder has
         selected. */
      BlueEmuWindow window;

      emu->Lock();
      int shown = emu->Windows(&window, 1);
      emu->Unlock();
      if (shown == 0)
        {
          [self command: OKey];
        }
    }
  return up;
}

- (void) wait: (NSTimeInterval)seconds
{
  [NSThread sleepForTimeInterval: seconds];
}

/* Shut Down is the last item of the Finder's Special menu, and there is no
   key for it: choose it with the mouse, after quitting what is in front of
   the Finder. */
- (void) shutDown
{
  [self stopGuest];
  /* Only when the guest has let go of the disk. */
  if (volume != nil && !emu->Running())
    {
      [self bringBack];
    }
}

- (void) stopGuest
{
  int left = 0, height = 0;

  if (!emu->Running() || !up)
    {
      return;
    }
  emu->SetPaused(0);
  for (int i = 0; i < 3 && ![self menu: "Special" left: &left height: &height]; i++)
    {
      [self command: QKey];
      [self wait: 3.0];
    }
  if ([self menu: "Special" left: &left height: &height])
    {
      emu->MouseMove(left + 10, 10);
      [self wait: 0.2];
      emu->MouseButton(1);
      [self wait: 0.5];
      /* The menu hangs below the 20 pixel menu bar. */
      for (int y = 28; y < 20 + height - 8; y += 16)
        {
          emu->MouseMove(left + 20, y);
          [self wait: 0.05];
        }
      emu->MouseMove(left + 20, 20 + height - 8);
      [self wait: 0.3];
      emu->MouseButton(0);
    }
  for (int i = 0; i < 200 && emu->Running(); i++)
    {
      [self wait: 0.1];
    }
  NSLog(@"Blue: the guest %@", emu->Running() ? @"did not shut down" : @"has shut down");
}
@end
