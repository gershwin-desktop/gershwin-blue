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

/* The systems on offer, the default first. */
static const struct { NSString *name, *path, *sha256; int size; }
Systems[] = {
  { @"6.0.8", @"Images/System%206.0.8%20HD.dsk",
    @"c8087de9c410360625ed1d3ca6f9f3b019af6ab469f422cf6a127fed84f0324e",
    31457280 },
  { @"6.0.7", @"Images/System%206.0.7%20HD.dsk",
    @"4a0c33fcf15e81fa20c831bb94d195b4a88e72bddb4ff015a8ea0b9518d07a2a",
    10485760 },
  { @"6.0.5", @"Images/System%206.0.5%20HD.dsk",
    @"8f788b630025a5e5839a3dffa0a7a8563c17e34824db720fbb07f8dd5e5f9c12",
    10485760 },
  { @"6.0.4", @"Images/System%206.0.4%20HD.dsk",
    @"cce9816fc2b31f05f9c27730c4d878f8a3fb49c3a95ee2c9a11ca938cc38c3de",
    10485760 },
  { @"6.0.3", @"Images/System%206.0.3%20HD.dsk",
    @"a65796a9e6bf5cb5b0020d592b6832d9beba28171b9558e2fbc88bbf3535a553",
    10485760 },
  { @"6.0.2", @"Images/System%206.0.2%20HD.dsk",
    @"271cd107b7b152bdf28a4ee401b817b1ccbfd11fa73bba313bf849df04a0da31",
    10485760 },
  { @"6.0", @"Images/System%206.0%20HD.dsk",
    @"9d64d6408439d0db0b28dc00ae76ec163a1043468259c769d893896d14a30e5b",
    10485760 },
  { @"5.1", @"Images/System%205.1%20HD.dsk",
    @"267f8ec2fc7051aa76b51a4dc2fb65707160892b8359806935e66827e3aa6070",
    5242880 },
  { @"5.0", @"Images/System%205.0%20HD.dsk",
    @"649802032cddb44c6160872e6b7f9601281caa1d1668170834d61788cf90d10d",
    5242880 },
  { @"4.1", @"Images/System%204.1.dsk",
    @"3e9376b95aa556b62ad736caeba1e6d3e3835e02e80862aeef8dc8c10c878214",
    1572864 },
  { @"4.0", @"Images/System%204.0.dsk",
    @"dfecdb9ed68c768bc3b817044a760157d60f2e9a84b96c435de2d6129af62aa8",
    1572864 },
  { @"3.3", @"Images/System%203.3.dsk",
    @"8fdc677cc9f24bab3eff8b2707544c2487b47235326cfc2df82c7642badb145f",
    819200 },
  { @"3.2", @"Images/System%203.2.dsk",
    @"33df10b319a5b0bd72300b5fd612e44e90487d74ac03c8ff1878920edc830c02",
    819200 },
  { @"3.0", @"Images/System%203.0.dsk",
    @"d8d01ba7462fc2171e8165cb18ea4c6137e67840e543d6884b742ea49608461a",
    819200 },
  { @"2.1", @"Images/System%202.1.dsk",
    @"4f3e63ad7ddee97cba6a7bccca72a207534581153fe78df0e6411c4bed85d600",
    819200 },
  { @"2.0", @"Images/System%202.0.dsk",
    @"0655aa5ac47a8bb750af162b5feeb5e336ec11a2f435b7f40f49bcfa079aa680",
    409600 },
  { @"1.1", @"Images/System%201.1.dsk",
    @"1e098bcb46d58bd35821afe0c5aebc2ae3f8394e6f7a20bf0409c838fd1d3386",
    409600 },
  { @"1.0", @"Images/System%201.0.dsk",
    @"c0ca4d4540acdd6d2870bd1f8da452068c551b7ac137fdc807223bd77748959f",
    419284 },
};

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
  return @"MiniVMac";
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

/* The chosen system's disk, in the backend's folder. */
- (NSString *) disk
{
  return [NSString stringWithFormat: @"System %@.dsk", Systems[chosen].name];
}

/* Systems before 2.1 came out before the file system with folders, and their
   Finder knows nothing of shared or library disks. */
- (BOOL) early
{
  return [Systems[chosen].name compare: @"2.1" options: NSNumericSearch]
    == NSOrderedAscending;
}

- (NSArray *) downloads
{
  return @[
    @{ @"file": @"Mac Plus ROM", @"what": @"Mac Plus ROM", @"url": RomURL,
       @"sha256":
         @"dd908e2b65772a6b1f0c859c24e9a0d3dcde17b1c6a24f4abd8955846d7895e7",
       @"size": @131072 },
    @{ @"file": [self disk], @"what": @"disk",
       @"url": [INFINITE_MAC stringByAppendingString: Systems[chosen].path],
       @"sha256": Systems[chosen].sha256,
       @"size": @(Systems[chosen].size) } ];
}

- (NSString *) downloadQuestion
{
  return [NSString stringWithFormat: @"It needs a Mac Plus ROM and a System "
    @"%@ disk, which are not on this computer. Blue can download them from "
    @"Infinite Mac (about %d MB).", Systems[chosen].name,
    Systems[chosen].size / 1000000 + 1];
}

- (BOOL) readsMFS
{
  return YES;
}

- (BOOL) hasDrives
{
  return ![self early];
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
    [folder stringByAppendingPathComponent: [self disk]]];
  /* This Mac cannot see a folder of this computer, so it gets what is in the
     shared one as a second disk.  What a run that did not end well left on it
     is brought back first. */
  volume = [folder stringByAppendingPathComponent: @"Shared.hfs"];
  [self bringBack];
  if ([self early])
    {
      volume = nil;
    }
  else
    {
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

- (void) doubleClickAtX: (int)x y: (int)y
{
  emu->MouseMove(x, y);
  [NSThread sleepForTimeInterval: 0.2];
  for (int i = 0; i < 2; i++)
    {
      emu->MouseButton(1);
      [NSThread sleepForTimeInterval: 0.06];
      emu->MouseButton(0);
      [NSThread sleepForTimeInterval: 0.1];
    }
}

/* The first Finders do not take Command-O for it.  System 1 puts the startup
   disk's icon where a 512 pixel wide screen has its right edge, System 2 at
   the screen's own. */
- (void) openFirstDisk
{
  int width = 512, height = 0;

  emu->Lock();
  emu->Screen(&width, &height);
  emu->Unlock();
  [self doubleClickAtX: [Systems[chosen].name hasPrefix: @"1."]
                          ? 472 : width - 40
                     y: 40];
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
      if (shown == 0 && [self early])
        {
          [self openFirstDisk];
        }
      else if (shown == 0)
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

  /* The first Finders have no Shut Down, and what is last in their Special
     menu is not something to choose unasked. */
  if (!emu->Running() || !up
      || [Systems[chosen].name compare: @"2.0" options: NSNumericSearch]
           == NSOrderedAscending)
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
  /* Systems before 4 start again instead of letting go of their disk: give
     them time to write what they hold, then leave. */
  int tries = [Systems[chosen].name compare: @"4.0" options: NSNumericSearch]
    == NSOrderedAscending ? 40 : 200;

  for (int i = 0; i < tries && emu->Running(); i++)
    {
      [self wait: 0.1];
    }
  NSLog(@"Blue: the guest %@", emu->Running() ? @"did not shut down" : @"has shut down");
}
@end
