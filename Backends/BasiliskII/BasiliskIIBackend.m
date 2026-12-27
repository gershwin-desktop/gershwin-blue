/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The backend for 68k guests, around the Basilisk II emulator. */

#import "BlueBackend.h"
#import "BlueQuiet.h"

#include <string.h>

/* Where Infinite Mac keeps them, pinned to what Blue was tried with. */
#define INFINITE_MAC @"https://raw.githubusercontent.com/mihaip/" \
  @"infinite-mac/176bc6cf402a937a32606e3d37883fcfe68fde34/"
static NSString * const RomURL = INFINITE_MAC @"src/Data/Quadra-650.rom";

/* The systems on offer, the default first.  "file" is the disk's name in the
   backend's folder. */
static const struct { NSString *name, *file, *path, *sha256; int size; }
Systems[] = {
  { @"7.5.5", @"Mac OS.dsk", @"Images/System%207.5.5%20HD.dsk",
    @"dff9fd33ff50b7d748fb6a5aab68c9ed67e9796c4714187726b63596a2445c26",
    83886080 },
  { @"7.5.3", @"System 7.5.3.dsk", @"Images/System%207.5.3%20HD.dsk",
    @"9959e69bf8cc0b290fb1c82c923173beaa7ad4cba97a481eb4f9405e5e2b3371",
    104857600 },
};

/* Mac key codes. */
enum { ReturnKey = 36, PowerKey = 127 };

@interface BasiliskIIBackend : NSObject <BlueBackend>
@end

@implementation BasiliskIIBackend
{
  const BlueEmuAPI *emu;
  NSDate *finderSince;
  BlueQuiet screenQuiet;
  BOOL up;
  int chosen;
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
  return @"BasiliskII";
}

- (const BlueEmuAPI *) emulator
{
  return emu;
}

- (NSArray *) systems
{
  NSMutableArray *names = [NSMutableArray array];

  for (unsigned i = 0; i < sizeof(Systems) / sizeof(Systems[0]); i++)
    {
      [names addObject: Systems[i].name];
    }
  return names;
}

- (void) useSystem: (NSString *)system
{
  NSUInteger i = [[self systems] indexOfObject: system];

  chosen = i == NSNotFound ? 0 : (int)i;
}

- (NSArray *) downloads
{
  return @[
    @{ @"file": @"Mac OS ROM", @"what": @"68k Mac ROM", @"url": RomURL,
       @"sha256":
         @"05ad753fb594e656cf078023ec189e09e2a7655a780de993b75b8c51ed6b09ca",
       @"size": @1048576 },
    @{ @"file": Systems[chosen].file, @"what": @"disk",
       @"url": [INFINITE_MAC stringByAppendingString: Systems[chosen].path],
       @"sha256": Systems[chosen].sha256,
       @"size": @(Systems[chosen].size) } ];
}

- (BOOL) readsMFS
{
  return YES;
}

- (BOOL) sharesRoot
{
  return YES;
}

- (BOOL) hasDrives
{
  return YES;
}

- (NSString *) downloadQuestion
{
  return [NSString stringWithFormat: @"It needs a 68k Mac ROM and a System %@ "
    @"disk, which are not on this computer. Blue can download them from "
    @"Infinite Mac (about %d MB).", Systems[chosen].name,
    Systems[chosen].size / 1000000 + 1];
}

- (NSString *) startInFolder: (NSString *)folder shared: (NSString *)shared
                      drives: (NSArray *)drives screen: (NSSize)screen
{
  NSString *vm = [folder stringByAppendingPathComponent: @"vm"];

  [[NSFileManager defaultManager] createDirectoryAtPath: vm
    withIntermediateDirectories: YES attributes: nil error: NULL];
  /* A Quadra 900 (model 14) with a 68040. */
  NSString *prefs = [NSString stringWithFormat:
    @"rom %@\ndisk %@\nextfs %@\nramsize 134217728\nscreen win/%d/%d\n"
    @"modelid 14\ncpu 4\nfpu true\nether slirp\nnogui true\nnocdrom true\n"
    @"ignoresegv true\nidlewait true\n",
    [folder stringByAppendingPathComponent: @"Mac OS ROM"],
    [folder stringByAppendingPathComponent: Systems[chosen].file],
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
  /* CurApName (a Pascal string) says "Finder" while System 7 is still
     starting, so wait until it and its menus have been there for a while.
     Other programs may come forward after that, as when a file is opened. */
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
  /* The desktop is drawn once the screen then holds still; something that
     keeps moving there must not hold Blue back for good. */
  NSTimeInterval quiet = BlueScreenQuiet(emu, &screenQuiet);
  NSTimeInterval finder = finderSince != nil
    ? -[finderSince timeIntervalSinceNow] : 0;

  up = (finder >= 1 && quiet >= 1) || finder > 8;
  return up;
}

- (void) tap: (int)key
{
  emu->Key(key, 1);
  [NSThread sleepForTimeInterval: 0.1];
  emu->Key(key, 0);
}

- (void) pressReturn
{
  [self tap: ReturnKey];
}

- (void) askToShutDown
{
  emu->SetPaused(0);
  /* The power key brings up the shut down dialog, Return confirms it. */
  [self tap: PowerKey];
  [self performSelector: @selector(pressReturn) withObject: nil
             afterDelay: 2.0];
}

- (void) shutDown
{
  if (!emu->Running() || !up)
    {
      /* The Mac is not listening yet, and the power key would upset it. */
      return;
    }
  emu->SetPaused(0);
  /* The power key brings up the shut down dialog. */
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
