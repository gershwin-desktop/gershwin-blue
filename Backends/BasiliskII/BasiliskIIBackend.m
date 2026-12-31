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

/* Where the zipped disks are. */
static NSString * const Releases = @"https://github.com/mihaip/infinite-mac/"
  @"releases/download/mac-os-disk-images-2025-11-30/";

/* The systems on offer, the default first.  "file" is the disk's name in the
   backend's folder; "member" is empty when the download is the disk itself;
   "model" is the Mac to be: a Quadra 900 (14), or for systems older than
   that one a IIci (5). */
static const struct
{
  NSString *name, *file, *path, *member, *sha256;
  int size, model;
} Systems[] = {
  { @"7.5.5", @"Mac OS.dsk",
    @"Images/System%207.5.5%20HD.dsk", @"",
    @"dff9fd33ff50b7d748fb6a5aab68c9ed67e9796c4714187726b63596a2445c26",
    83886080, 14 },
  { @"8.1", @"Mac OS 8.1.dsk",
    @"Mac.OS.8.1.HD.dsk.zip", @"Mac OS 8.1 HD.dsk",
    @"ba864f109fb735b1bb660c97d496db8e3bea1fc08ee2b9d7c451e6f554b31f34",
    20783891, 14 },
  { @"8.0", @"Mac OS 8.0.dsk",
    @"Mac.OS.8.0.HD.dsk.zip", @"Mac OS 8.0 HD.dsk",
    @"ff88d13fee6542bcda275eb13a0e95fdca83eaf8c0b7af435fccbf4c4b6f66a8",
    21849059, 14 },
  { @"7.6.1", @"Mac OS 7.6.1.dsk",
    @"Mac.OS.7.6.1.HD.dsk.zip", @"Mac OS 7.6.1 HD.dsk",
    @"27b532900d3466331ec0f5b5264d34369dfbe5aceb7c8acf80b17934ce41665e",
    25070136, 14 },
  { @"7.6", @"Mac OS 7.6.dsk",
    @"Mac.OS.7.6.HD.dsk.zip", @"Mac OS 7.6 HD.dsk",
    @"4d2f89fc21481f869d5641eb7bd8b1ebd0703167cc79478b8f40899cfff4bc3d",
    17909800, 14 },
  { @"7.5.3", @"System 7.5.3.dsk",
    @"Images/System%207.5.3%20HD.dsk", @"",
    @"9959e69bf8cc0b290fb1c82c923173beaa7ad4cba97a481eb4f9405e5e2b3371",
    104857600, 14 },
  { @"7.5.1", @"System 7.5.1.dsk",
    @"Images/System%207.5.1%20HD.dsk", @"",
    @"5cf9dd874e0a94b744d6370947fb151439c82108de0feb99228e0df6bb94cd5f",
    41943040, 14 },
  { @"7.5", @"System 7.5.dsk",
    @"Images/System%207.5%20HD.dsk", @"",
    @"5ac252d7d785579d8423f1158f0abec16c10c73e0b80228d4aeed2237527371e",
    41943040, 14 },
  { @"7.1.1", @"System 7.1.1.dsk",
    @"Images/System%207.1.1%20HD.dsk", @"",
    @"76cb83883c8896e8ee38f3d3dad6cc647bdceb256a60f0bfe789f3bea8ec81da",
    41943040, 5 },
  { @"7.1", @"System 7.1.dsk",
    @"Images/System%207.1%20HD.dsk", @"",
    @"c448cd03f2098d0d58448e0c82d49f11cbedb9fb85b3aeac9cb6c9f5df5618ae",
    41943040, 5 },
  { @"7.0.1", @"System 7.0.1.dsk",
    @"Images/System%207.0.1%20HD.dsk", @"",
    @"b0132804ec4b7b06d2d6fa0190a6f6b979c0581c1c51b98af5bc813a2a9c3427",
    41943040, 5 },
  { @"7.0", @"System 7.0.dsk",
    @"Images/System%207.0%20HD.dsk", @"",
    @"691e76c73a88cd04ced93ec2c84661ca4d900581790e65188ce495f381b005b1",
    41943040, 5 },
};

/* MacPhoenix's ROM backend is this one around another emulator, and says
   otherwise here. */
#ifndef BACKEND_NAME
#define BACKEND_NAME @"BasiliskII"
#define BACKEND_HAS_DRIVES YES
#define BACKEND_SHARES_ROOT YES
#endif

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
  return BACKEND_NAME;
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
  BOOL zipped = [Systems[chosen].member length] > 0;
  NSMutableDictionary *disk = [NSMutableDictionary dictionaryWithDictionary:
    @{ @"file": Systems[chosen].file, @"what": @"disk",
       @"url": [(zipped ? Releases : INFINITE_MAC)
                 stringByAppendingString: Systems[chosen].path],
       @"sha256": Systems[chosen].sha256,
       @"size": @(Systems[chosen].size) }];

  if (zipped)
    {
      [disk setObject: Systems[chosen].member forKey: @"member"];
    }
  return @[
    @{ @"file": @"Mac OS ROM", @"what": @"68k Mac ROM", @"url": RomURL,
       @"sha256":
         @"05ad753fb594e656cf078023ec189e09e2a7655a780de993b75b8c51ed6b09ca",
       @"size": @1048576 },
    disk ];
}

- (BOOL) readsMFS
{
  return YES;
}

- (BOOL) sharesRoot
{
  return BACKEND_SHARES_ROOT;
}

- (BOOL) hasDrives
{
  return BACKEND_HAS_DRIVES;
}

- (NSString *) downloadQuestion
{
  return [NSString stringWithFormat: @"It needs a 68k Mac ROM and a %@ %@ "
    @"disk, which are not on this computer. Blue can download them from "
    @"Infinite Mac (about %d MB).", [Systems[chosen].name compare: @"7.6"
      options: NSNumericSearch] == NSOrderedAscending ? @"System" : @"Mac OS",
    Systems[chosen].name, Systems[chosen].size / 1000000 + 1];
}

- (NSString *) startInFolder: (NSString *)folder shared: (NSString *)shared
                      drives: (NSArray *)drives screen: (NSSize)screen
{
  NSString *vm = [folder stringByAppendingPathComponent: @"vm"];

  [[NSFileManager defaultManager] createDirectoryAtPath: vm
    withIntermediateDirectories: YES attributes: nil error: NULL];
  /* 7.1 and 7.1.1 crash at startup when a large screen starts with many
     colours.  Millions were fine under 2 MB of pixels, thousands up to
     1920 x 1200, 256 colours up to 3840 x 2160. */
  int bits = 32;
  if ([Systems[chosen].name hasPrefix: @"7.1"])
    {
      double pixels = screen.width * screen.height;

      bits = pixels < 524288 ? 32 : pixels <= 1920 * 1200 ? 16 : 8;
    }

  /* A 68040 with the ROM of a Quadra 650. */
  NSString *prefs = [NSString stringWithFormat:
    @"rom %@\ndisk %@\nextfs %@\nramsize 134217728\nscreen win/%d/%d/%d\n"
    @"modelid %d\ncpu 4\nfpu true\nether slirp\nnogui true\nnocdrom true\n"
    @"ignoresegv true\nidlewait true\n",
    [folder stringByAppendingPathComponent: @"Mac OS ROM"],
    [folder stringByAppendingPathComponent: Systems[chosen].file],
    shared, (int)screen.width, (int)screen.height, bits,
    Systems[chosen].model];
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

/* Systems before 7.5 do not answer the power key here, so Shut Down, the last
   item of the Finder's Special menu, is chosen with the mouse.  NO for later
   systems, or when the program in front has no such menu. */
- (BOOL) chooseShutDown
{
  if ([Systems[chosen].name compare: @"7.5" options: NSNumericSearch]
        != NSOrderedAscending)
    {
      return NO;
    }

  uint32_t handle = [self read: 0x0a1c length: 4] & 0x7fffffff;
  uint32_t list = [self read: handle length: 4] & 0x7fffffff;
  unsigned last = [self read: list length: 2];

  for (unsigned at = 6; list != 0 && at <= last && at <= 6 * 32; at += 6)
    {
      handle = [self read: list + at length: 4] & 0x7fffffff;
      uint32_t menu = [self read: handle length: 4] & 0x7fffffff;
      char name[8] = { 0 };

      if (!emu->Peek(menu + 14, name, sizeof(name))
          || memcmp(name, "\007Special", 8) != 0)
        {
          continue;
        }
      int left = [self read: list + at + 4 length: 2];

      emu->MouseMove(left + 10, 10);
      [NSThread sleepForTimeInterval: 0.2];
      emu->MouseButton(1);
      [NSThread sleepForTimeInterval: 0.5];
      /* Its height is only known once it has been drawn. */
      int height = [self read: menu + 4 length: 2];

      if (height > 400)
        {
          height = 0;
        }
      /* The menu hangs below the 20 pixel menu bar. */
      for (int y = 28; y < 20 + height - 8; y += 16)
        {
          emu->MouseMove(left + 20, y);
          [NSThread sleepForTimeInterval: 0.05];
        }
      emu->MouseMove(left + 20, 20 + height - 8);
      [NSThread sleepForTimeInterval: 0.3];
      emu->MouseButton(0);
      return YES;
    }
  return NO;
}

- (void) askToShutDown
{
  emu->SetPaused(0);
  if ([self chooseShutDown])
    {
      return;
    }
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
  if (![self chooseShutDown])
    {
      /* The power key brings up the shut down dialog. */
      [self tap: PowerKey];
      [NSThread sleepForTimeInterval: 2.0];
      [self tap: ReturnKey];
    }
  for (int i = 0; i < 200 && emu->Running(); i++)
    {
      [NSThread sleepForTimeInterval: 0.1];
    }
  NSLog(@"Blue: the guest %@", emu->Running() ? @"did not shut down" : @"has shut down");
}
@end
