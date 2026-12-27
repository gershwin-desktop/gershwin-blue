/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The backend for PowerPC guests, around the SheepRazor emulator. */

/* For memmem. */
#define _GNU_SOURCE
#import "BlueBackend.h"
#import "BlueQuiet.h"

#include <fcntl.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

/* Where Infinite Mac keeps them, pinned to what Blue was tried with. */
static NSString * const Sources = @"https://raw.githubusercontent.com/mihaip/"
  @"infinite-mac/176bc6cf402a937a32606e3d37883fcfe68fde34/";
static NSString * const Disks = @"https://github.com/mihaip/infinite-mac/"
  @"releases/download/mac-os-disk-images-2025-11-30/";

/* A system that can be started: the ROM it runs on and its disk.  "file" is
   the disk's name in the backend's folder; "member" is empty when the
   download is the disk itself. */
typedef struct
{
  NSString *name, *file, *path, *member, *sha256;
  int size;
  BOOL oldRom;
} System;

static const System Systems[] = {
  { @"9.0.4", @"Mac OS.dsk", @"Mac.OS.9.0.4.HD.dsk.zip",
    @"Mac OS 9.0.4 HD.dsk",
    @"b9e141c1a9bf5794831c411c8dd2b9d27eedd4bfa3a6d2ece1cac5a803aff7e4",
    74324313, NO },
  { @"9.0", @"Mac OS 9.0.dsk", @"Mac.OS.9.0.HD.dsk.zip",
    @"Mac OS 9.0 HD.dsk",
    @"6fd433cd1d3e2268234d9b4377f0c12a4f9e7fe5fe9e1e5bb153882443d68a2e",
    69700673, NO },
  { @"8.6", @"Mac OS 8.6.dsk", @"Mac.OS.8.6.HD.dsk.zip",
    @"Mac OS 8.6 HD.dsk",
    @"2653032f568653bbdee0db030af66bb0ae31da697493b980bbfa1efc13b02763",
    60231352, NO },
  { @"8.5", @"Mac OS 8.5.dsk", @"Mac.OS.8.5.HD.dsk.zip",
    @"Mac OS 8.5 HD.dsk",
    @"74290963a1dcc8eba772b015a3082da9e82fb14348ed4b644b47be4599a016df",
    56944553, YES },
  { @"7.5.5", @"System 7.5.5.dsk",
    @"Images/System%207.5.5%20HD.dsk", @"",
    @"dff9fd33ff50b7d748fb6a5aab68c9ed67e9796c4714187726b63596a2445c26",
    83886080, YES },
  { @"7.5.3", @"Mac OS 7.5.3.dsk",
    @"Images/System%207.5.3%20%28PPC%29%20HD.dsk", @"",
    @"42affb47210f5284f990d3ca83fc553241160ab32bb638130979051a824f793f",
    104857600, YES },
};

/* Mac key codes. */
enum { ReturnKey = 36, PowerKey = 127 };

/* The disks of 8.5 to 9.0.4 have AppleTalk off, and their AppleTalk
   settings are for another machine's Ethernet port, so that turning it on
   falls back to the serial port.  Puts this machine's port in their place,
   and switches AppleTalk on in the parameter memory.  Once for each disk
   file; what the user chooses afterwards stays. */
static void TurnOnAppleTalk(NSString *folder, NSString *disk, NSString *nvram)
{
  /* The settings' bytes before and after the port, which is between. */
  static const uint8_t before[] = { 0, 0, 0, 8, 0, 1, 0, 0x44, 0, 0, 2, 0x4a };
  static const uint8_t after[] = { 0, 3, 0, 0xc8 };
  static const uint8_t port[] = { 5, 1, 0, 0 };
  NSString *note = [disk stringByAppendingString: @".network"];
  struct stat s;
  int fd;

  if (stat([disk fileSystemRepresentation], &s) != 0)
    {
      return;
    }

  NSString *file = [NSString stringWithFormat: @"%llu",
                             (unsigned long long)s.st_ino];

  if ([[NSString stringWithContentsOfFile: note
                                 encoding: NSUTF8StringEncoding
                                    error: NULL] isEqualToString: file]
      || (fd = open([disk fileSystemRepresentation], O_RDWR)) < 0)
    {
      return;
    }

  uint8_t *map = mmap(NULL, s.st_size, PROT_READ | PROT_WRITE, MAP_SHARED,
                      fd, 0);

  close(fd);
  if (map == MAP_FAILED)
    {
      return;
    }
  for (uint8_t *p = map, *end = map + s.st_size;
       (p = memmem(p, end - p, before, sizeof(before))) != NULL; p++)
    {
      uint8_t *at = p + sizeof(before);

      if (at + sizeof(port) + sizeof(after) <= end
          && memcmp(at + sizeof(port), after, sizeof(after)) == 0)
        {
          memcpy(at, port, sizeof(port));
        }
    }
  munmap(map, s.st_size);

  /* Parameter memory from a start before this; a new one is made so. */
  NSMutableData *memory = [NSMutableData dataWithContentsOfFile: nvram];

  if ([memory length] > 0x13e3)
    {
      uint8_t *pram = [memory mutableBytes];

      pram[0x1313] = 0x21;
      pram[0x13e1] = 0x01;
      pram[0x13e3] = 0x0a;
      [memory writeToFile: nvram atomically: YES];
    }
  [file writeToFile: note atomically: YES
           encoding: NSUTF8StringEncoding error: NULL];
}

@interface SheepRazorBackend : NSObject <BlueBackend>
@end

@implementation SheepRazorBackend
{
  const BlueEmuAPI *emu;
  NSDate *finderSince;
  BlueQuiet screenQuiet;
  BOOL up;
  System chosen;
}

- (instancetype) init
{
  if ((self = [super init]))
    {
      emu = BlueEmuGetAPI();
      chosen = Systems[0];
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
  for (unsigned i = 0; i < sizeof(Systems) / sizeof(Systems[0]); i++)
    {
      if ([Systems[i].name isEqualToString: system])
        {
          chosen = Systems[i];
        }
    }
}

- (NSString *) rom
{
  return chosen.oldRom ? @"Power Macintosh ROM" : @"Mac OS ROM";
}

- (NSArray *) downloads
{
  NSDictionary *rom = chosen.oldRom
    ? @{ @"file": [self rom], @"what": @"ROM",
         @"url": [Sources stringByAppendingString:
                            @"src/Data/Power-Macintosh-9500.rom"],
         @"sha256":
           @"fd13c05d678bbc7bbb527f7f418cd2dbada522af422a97452eee3bfc5010f032",
         @"size": @4194304 }
    : @{ @"file": [self rom], @"what": @"ROM",
         @"url": [Sources stringByAppendingString: @"src/Data/New-World.rom"],
         @"sha256":
           @"18da89e42c7cb68bffe0ec8e404ddd6b2527947d8d5fb6f694a49b2d4a89d2bd",
         @"size": @1945746 };
  BOOL zipped = [chosen.member length] > 0;
  NSMutableDictionary *disk = [NSMutableDictionary dictionaryWithDictionary:
    @{ @"file": chosen.file, @"what": @"disk",
       @"url": [(zipped ? Disks : Sources)
                 stringByAppendingString: chosen.path],
       @"sha256": chosen.sha256, @"size": @(chosen.size) }];

  if (zipped)
    {
      disk[@"member"] = chosen.member;
    }
  return @[ rom, disk ];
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
  return [NSString stringWithFormat:
    @"It needs a ROM and a disk with system %@, which are not on this "
    @"computer. Blue can download them from Infinite Mac (about %d MB).",
    chosen.name,
    (chosen.size + (chosen.oldRom ? 4194304 : 1945746) + 500000) / 1000000];
}

- (NSString *) startInFolder: (NSString *)folder shared: (NSString *)shared
                      drives: (NSArray *)drives screen: (NSSize)screen
{
  NSString *vm = [folder stringByAppendingPathComponent: @"vm.sheepvm"];

  [[NSFileManager defaultManager] createDirectoryAtPath: vm
    withIntermediateDirectories: YES attributes: nil error: NULL];
  /* An eighth of this computer's memory, from 128 to 512 MB. */
  unsigned long long ram = [[NSProcessInfo processInfo] physicalMemory] / 8;

  ram = MIN(MAX(ram, 128ULL << 20), 512ULL << 20) & ~((1ULL << 20) - 1);

  NSString *prefs = [NSString stringWithFormat:
    @"rom %@\ndisk %@\nextfs %@\nextfsname %@\nramsize %llu\nscreen win/%d/%d\n"
    @"ether slirp\nnogui true\nnocdrom true\n",
    [folder stringByAppendingPathComponent: [self rom]],
    [folder stringByAppendingPathComponent: chosen.file],
    shared, [shared isEqualToString: @"/"] ? @"Gershwin" : [shared lastPathComponent],
    ram, (int)screen.width, (int)screen.height];
  for (NSString *drive in drives)
    {
      prefs = [prefs stringByAppendingFormat: @"disk %@\n", drive];
    }
  if (![prefs writeToFile: [vm stringByAppendingPathComponent: @"prefs"]
               atomically: YES encoding: NSUTF8StringEncoding error: NULL])
    {
      return @"Blue could not write the emulator's settings.";
    }
  TurnOnAppleTalk(folder, [folder stringByAppendingPathComponent: chosen.file],
                  [vm stringByAppendingPathComponent: @"nvram"]);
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
  /* The desktop is drawn once the screen then holds still; something that
     keeps moving there must not hold Blue back for good. */
  NSTimeInterval quiet = BlueScreenQuiet(emu, &screenQuiet);
  NSTimeInterval finder = finderSince != nil
    ? -[finderSince timeIntervalSinceNow] : 0;

  up = (finder >= 1 && quiet >= 1) || finder > 5;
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
