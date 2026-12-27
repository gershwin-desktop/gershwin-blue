/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The backend that emulates a Power Macintosh G3 with DingusPPC.  Blue shows
   its screen as a whole. */

#import "BlueBackend.h"
#import "BlueQuiet.h"

#include <string.h>
#include "BlueMacName.h"
#include "BlueSharedVolume.h"

/* Where Infinite Mac keeps them, pinned to what Blue was tried with. */
#define DATA @"https://raw.githubusercontent.com/mihaip/infinite-mac/" \
  @"176bc6cf402a937a32606e3d37883fcfe68fde34/src/Data/"
#define DISKS @"https://github.com/mihaip/infinite-mac/releases/download/" \
  @"mac-os-disk-images-2025-11-30/"

/* Mac key codes. */
enum { ReturnKey = 36, PowerKey = 127 };

/* The systems on offer, the default first. */
static const struct { const char *name, *sha256; int size; } Systems[] = {
  { "Mac OS 9.2.2",
    "61df993c663a6bb81d4df3bedbc8ebc1b2479740cdcdc9abb176ed108a60c90a", 146126856 },
  { "Mac OS 9.1",
    "f82ef043f47b64cb528f579d0637d33a260d361ba84104d32053fc5c898cd8b3", 109622362 },
  { "Mac OS 9.0.4",
    "b9e141c1a9bf5794831c411c8dd2b9d27eedd4bfa3a6d2ece1cac5a803aff7e4", 74324313 },
  { "Mac OS 9.0",
    "6fd433cd1d3e2268234d9b4377f0c12a4f9e7fe5fe9e1e5bb153882443d68a2e", 69700673 },
  { "Mac OS 8.6",
    "2653032f568653bbdee0db030af66bb0ae31da697493b980bbfa1efc13b02763", 60231352 },
  { "Mac OS 8.5",
    "74290963a1dcc8eba772b015a3082da9e82fb14348ed4b644b47be4599a016df", 56944553 },
};

/* The monitors DingusPPC can pretend to have that know one size only, so
   that Mac OS takes that one; largest first. */
static const struct { int width, height; const char *name; } Monitors[] = {
  { 1152, 870, "MacColor21in" }, { 1024, 768, "MacRGB19in" },
  { 832, 624, "MacRGB16in" }, { 640, 480, "HiRes12-14in" },
};

@interface DingusPPCBackend : NSObject <BlueBackend>
@end

@implementation DingusPPCBackend
{
  const BlueEmuAPI *emu;
  int chosen;
  NSString *volume;             /* the shared folder as a disk */
  NSDate *finderSince;          /* the Finder has had its menus */
  BlueQuiet screenQuiet;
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
  return @"DingusPPC";
}

- (const BlueEmuAPI *) emulator
{
  return emu;
}

/* Its windows are read from the guest's memory and shown one by one.  The
   default DingusPPCWholeScreen shows the screen in one window instead, for a
   guest whose windows cannot be read. */
- (BOOL) showsWholeScreen
{
  return [[NSUserDefaults standardUserDefaults]
           boolForKey: @"DingusPPCWholeScreen"];
}

/* Its CD-ROM drive takes any disk image, read-only, one at a time. */
- (BOOL) hasDrives
{
  return YES;
}

- (int) driveCount
{
  return 1;
}

- (NSArray *) systems
{
  NSMutableArray *names = [NSMutableArray array];

  for (unsigned i = 0; i < sizeof(Systems) / sizeof(Systems[0]); i++)
    {
      [names addObject: @(Systems[i].name)];
    }
  return names;
}

- (void) useSystem: (NSString *)system
{
  NSUInteger i = [[self systems] indexOfObject: system];

  chosen = i == NSNotFound ? 0 : (int)i;
}

/* The disk of the chosen system, in the backend's folder. */
- (NSString *) disk
{
  return [@(Systems[chosen].name) stringByAppendingString: @".dsk"];
}

- (NSArray *) downloads
{
  NSString *member = [NSString stringWithFormat: @"%s HD.dsk",
                                                 Systems[chosen].name];
  NSString *url = [DISKS stringByAppendingFormat: @"%@.zip",
    [member stringByReplacingOccurrencesOfString: @" " withString: @"."]];

  return @[
    @{ @"file": @"Mac OS ROM", @"what": @"Power Mac G3 ROM",
       @"url": DATA @"Power-Macintosh-G3.rom",
       @"sha256":
         @"6e389f7f2621d0a8e0302a68946cb49eef4fe17a650a0b5da1c0314e53b5c55c",
       @"size": @4194304 },
    @{ @"file": @"Disk Driver.hda", @"what": @"disk driver",
       @"url": DATA @"Device%20Image%20Header%20%28All%20Drivers%29.hda",
       @"sha256":
         @"6f0e41c1f9694d25a9620e8d150c267bb07dca2ce06e85d51e3e3d53eab7b17b",
       @"size": @933888 },
    @{ @"file": [self disk], @"what": @(Systems[chosen].name), @"url": url,
       @"sha256": @(Systems[chosen].sha256),
       @"size": @(Systems[chosen].size), @"member": member } ];
}

- (NSString *) downloadQuestion
{
  return [NSString stringWithFormat: @"It needs a Power Mac G3 ROM and a "
    @"%s disk, which are not on this computer. Blue can download them from "
    @"Infinite Mac (about %d MB).", Systems[chosen].name,
    Systems[chosen].size / 1000000 + 5];
}

- (NSString *) startInFolder: (NSString *)folder shared: (NSString *)shared
                      drives: (NSArray *)drives screen: (NSSize)screen
{
  NSString *vm = [folder stringByAppendingPathComponent: @"vm"];
  unsigned m = 0, last = sizeof(Monitors) / sizeof(Monitors[0]) - 1;

  [[NSFileManager defaultManager] createDirectoryAtPath: vm
    withIntermediateDirectories: YES attributes: nil error: NULL];
  while (m < last && (Monitors[m].width > screen.width
                      || Monitors[m].height > screen.height))
    {
      m++;
    }
  NSString *prefs = [NSString stringWithFormat:
    @"folder %@\nbootrom %@\nheader %@\nhdd_img %@\nmachine pmg3dt\n"
    @"rambank1_size 256\ngfxmem_size 6\nmon_id %s\n",
    vm, [folder stringByAppendingPathComponent: @"Mac OS ROM"],
    [folder stringByAppendingPathComponent: @"Disk Driver.hda"],
    [folder stringByAppendingPathComponent: [self disk]], Monitors[m].name];
  /* They share the CD-ROM drive of the machine (drives_blue.cpp). */
  for (NSString *drive in drives)
    {
      prefs = [prefs stringByAppendingFormat: @"drive %@\n", drive];
    }
  /* It cannot show a folder either, so the guest gets what is in the shared
     one as a second volume.  What a run that did not end well left on it is
     brought back first. */
  volume = [folder stringByAppendingPathComponent: @"Shared.hfs"];
  [self bringBack];
  char name[BlueMacNameSize];
  BlueMacName([[shared lastPathComponent] fileSystemRepresentation], name);
  int left = BlueSharedVolumeCreate([shared fileSystemRepresentation],
    [volume fileSystemRepresentation], name, 256 << 20);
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

/* Mac OS has its Finder and menus.  Shown whole, the screen is worth showing
   as soon as something is on it: it stays black while the machine tests
   itself. */
- (BOOL) booted
{
  if (![self showsWholeScreen])
    {
      return [self finderUp];
    }
  BOOL shows = NO;
  int width, height;

  emu->Lock();
  const uint32_t *screen = emu->Screen(&width, &height);
  for (int i = 0; screen != NULL && i < width * height && !shows; i += 97)
    {
      shows = (screen[i] & 0xffffff) != 0;
    }
  emu->Unlock();
  return shows;
}

- (uint32_t) read: (uint32_t)address length: (int)length
{
  uint8_t p[4] = { 0 };
  uint32_t v = 0;

  emu->Peek(address, p, length);
  for (int i = 0; i < length; i++)
    {
      v = (v << 8) | p[i];
    }
  return v;
}

/* CurApName says "Finder" while Mac OS is still starting, so wait until it
   has its menus, and a little longer. */
- (BOOL) finderUp
{
  char name[8] = { 0 };

  if (finderSince == nil && emu->Peek(0x910, name, sizeof(name))
      && memcmp(name, "\006Finder", 7) == 0)
    {
      uint32_t list = [self read: 0x0a1c length: 4] & 0x7fffffff;
      uint32_t menus = [self read: list length: 4] & 0x7fffffff;

      if (menus != 0 && [self read: menus length: 2] != 0)
        {
          finderSince = [NSDate date];
        }
    }
  NSTimeInterval quiet = BlueScreenQuiet(emu, &screenQuiet);
  NSTimeInterval finder = finderSince != nil
    ? -[finderSince timeIntervalSinceNow] : 0;

  /* As in SheepRazor: once the screen holds still the desktop is drawn. */
  return (finder >= 1 && quiet >= 1) || finder > 5;
}

/* Mac OS has got as far as the Finder, which hears the power key. */
- (BOOL) listening
{
  /* The list of programs, when there is one, says whether the Finder runs,
     also while another program is in front. */
  NSMutableData *list = [NSMutableData dataWithLength:
    BlueEmuAppMax * sizeof(BlueEmuApp)];
  BlueEmuApp *apps = [list mutableBytes];
  int n = emu->Apps != NULL ? emu->Apps(apps, BlueEmuAppMax) : 0;

  for (int i = 0; i < n; i++)
    {
      if (apps[i].finder)
        {
          return YES;
        }
    }
  /* CurApName, a Pascal string, names whatever has the processor at the
     moment, so it is looked at for a while. */
  for (int i = 0; i < 100; i++)
    {
      char name[8] = { 0 };

      if (emu->Peek(0x910, name, sizeof(name))
          && memcmp(name, "\006Finder", 7) == 0)
        {
          return YES;
        }
      [NSThread sleepForTimeInterval: 0.02];
    }
  return NO;
}

- (void) tap: (int)key
{
  emu->Key(key, 1);
  [NSThread sleepForTimeInterval: 0.2];
  emu->Key(key, 0);
}

- (void) shutDown
{
  [self stopGuest];
  /* Only when the guest has let go of the disk. */
  if (!emu->Running())
    {
      [self bringBack];
    }
}

- (void) stopGuest
{
  if (!emu->Running() || ![self listening])
    {
      return;
    }
  emu->SetPaused(0);
  /* The power key brings up the shut down dialog. */
  [self tap: PowerKey];
  [NSThread sleepForTimeInterval: 3.0];
  [self tap: ReturnKey];
  for (int i = 0; i < 600 && emu->Running(); i++)
    {
      [NSThread sleepForTimeInterval: 0.1];
    }
  NSLog(@"Blue: the guest %@", emu->Running() ? @"did not shut down" : @"has shut down");
}
@end
