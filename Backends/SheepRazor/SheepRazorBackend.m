/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/* The backend for PowerPC guests, around the SheepRazor emulator. */

#import "BlueBackend.h"

#include <string.h>

/* Where Infinite Mac keeps them, pinned to what Blue was tried with. */
static NSString * const RomURL = @"https://raw.githubusercontent.com/mihaip/"
  @"infinite-mac/176bc6cf402a937a32606e3d37883fcfe68fde34/src/Data/New-World.rom";
static NSString * const DiskURL = @"https://github.com/mihaip/infinite-mac/"
  @"releases/download/mac-os-disk-images-2025-11-30/Mac.OS.9.0.4.HD.dsk.zip";

/* Mac key codes. */
enum { ReturnKey = 36, PowerKey = 127 };

@interface SheepRazorBackend : NSObject <BlueBackend>
@end

@implementation SheepRazorBackend
{
  const BlueEmuAPI *emu;
  NSDate *finderSince;
  BOOL up;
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
  return @"SheepRazor";
}

- (const BlueEmuAPI *) emulator
{
  return emu;
}

- (NSArray *) downloads
{
  return @[
    @{ @"file": @"Mac OS ROM", @"what": @"Mac OS ROM", @"url": RomURL,
       @"sha256":
         @"18da89e42c7cb68bffe0ec8e404ddd6b2527947d8d5fb6f694a49b2d4a89d2bd",
       @"size": @1945746 },
    @{ @"file": @"Mac OS.dsk", @"what": @"Mac OS disk", @"url": DiskURL,
       @"sha256":
         @"b9e141c1a9bf5794831c411c8dd2b9d27eedd4bfa3a6d2ece1cac5a803aff7e4",
       @"size": @74324313, @"member": @"Mac OS 9.0.4 HD.dsk" } ];
}

- (BOOL) hasDrives
{
  return YES;
}

- (NSString *) downloadQuestion
{
  return @"It needs a Mac OS ROM and a Mac OS 9 disk, which are not on "
    @"this computer. Blue can download them from Infinite Mac "
    @"(about 76 MB, 202 MB once unpacked).";
}

- (NSString *) startInFolder: (NSString *)folder shared: (NSString *)shared
                      drives: (NSArray *)drives screen: (NSSize)screen
{
  NSString *vm = [folder stringByAppendingPathComponent: @"vm.sheepvm"];

  [[NSFileManager defaultManager] createDirectoryAtPath: vm
    withIntermediateDirectories: YES attributes: nil error: NULL];
  NSString *prefs = [NSString stringWithFormat:
    @"rom %@\ndisk %@\nextfs %@\nramsize 134217728\nscreen win/%d/%d\n"
    @"ether slirp\nnogui true\nnocdrom true\n",
    [folder stringByAppendingPathComponent: @"Mac OS ROM"],
    [folder stringByAppendingPathComponent: @"Mac OS.dsk"],
    shared, (int)screen.width, (int)screen.height];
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

/* A big-endian number in guest memory; 0 when it cannot be read. */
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

- (BOOL) booted
{
  /* CurApName (a Pascal string) says "Finder" while Mac OS is still
     starting, so wait until it has its menus, and a little longer.  A
     startup item or an opened file may take the front from then on. */
  if (finderSince == nil)
    {
      char name[8] = { 0 };
      BOOL read = emu->Peek(0x910, name, sizeof(name)) != 0;
      uint32_t list = [self read: 0x0a1c length: 4] & 0x7fffffff;
      uint32_t menus = [self read: list length: 4] & 0x7fffffff;

      if (read && memcmp(name, "\006Finder", 7) == 0
          && [self read: menus length: 2] != 0)
        {
          finderSince = [NSDate date];
        }
    }
  up = finderSince != nil && -[finderSince timeIntervalSinceNow] > 5;
  return up;
}

- (void) tap: (int)key
{
  emu->Key(key, 1);
  [NSThread sleepForTimeInterval: 0.1];
  emu->Key(key, 0);
}

- (void) shutDown
{
  if (!emu->Running() || !up)
    {
      /* Mac OS is not listening yet, and the power key would upset it. */
      return;
    }
  emu->SetPaused(0);
  /* The power key brings up Mac OS's shut down dialog. */
  [self tap: PowerKey];
  [NSThread sleepForTimeInterval: 2.0];
  [self tap: ReturnKey];
  for (int i = 0; i < 200 && emu->Running(); i++)
    {
      [NSThread sleepForTimeInterval: 0.1];
    }
  NSLog(@"Blue: the guest %@", emu->Running() ? @"did not shut down" : @"has shut down");
}
@end
