/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import "BlueEmulator.h"
#import "BlueFiles.h"
#import "BlueGuest.h"
#import "Emulator/BlueEmu.h"

/* Mac key codes. */
enum { ReturnKey = 36, PowerKey = 127 };

static void Tap(int key)
{
  BlueEmuKey(key, 1);
  [NSThread sleepForTimeInterval: 0.1];
  BlueEmuKey(key, 0);
}

@implementation BlueEmulator
{
  NSString *folder;
  BOOL started;
  NSDate *finderSince;
  BOOL up;
}

- (instancetype) initWithFolder: (NSString *)path
{
  if ((self = [super init]))
    {
      folder = path;
    }
  return self;
}

- (NSString *) start
{
  NSString *shared = BlueFilesSharedFolder();
  NSString *vm = [folder stringByAppendingPathComponent: @"vm.sheepvm"];
  NSSize screen = [[NSScreen mainScreen] frame].size;

  [[NSFileManager defaultManager] createDirectoryAtPath: vm
    withIntermediateDirectories: YES attributes: nil error: NULL];
  NSString *prefs = [NSString stringWithFormat:
    @"rom %@\ndisk %@\nextfs %@\nramsize 134217728\nscreen win/%d/%d\n"
    @"ether slirp\nnogui true\nnocdrom true\n",
    [folder stringByAppendingPathComponent: @"Mac OS ROM"],
    [folder stringByAppendingPathComponent: @"Mac OS.dsk"],
    shared, (int)screen.width, (int)screen.height];
  if (![prefs writeToFile: [vm stringByAppendingPathComponent: @"prefs"]
               atomically: YES encoding: NSUTF8StringEncoding error: NULL])
    {
      return @"Blue could not write the emulator's settings.";
    }
  if (!BlueEmuStart([vm fileSystemRepresentation]))
    {
      return @"The emulator could not be started.";
    }
  started = YES;
  return nil;
}

- (BOOL) running
{
  return started && BlueEmuRunning();
}

- (BOOL) booted
{
  /* CurApName (a Pascal string) says "Finder" while Mac OS is still
     starting, so wait until it and its menus have held for a while.  The
     Control Strip takes turns with the Finder once all is running. */
  NSData *current = BlueGuestPeek(0x910, 8);
  const char *name = [current bytes];
  uint32_t menus = BlueGuestRead(BlueGuestRead(0x0a1c, 4) & 0x7fffffff, 4);
  BOOL finder = current != nil && memcmp(name, "\006Finder", 7) == 0
    && BlueGuestRead(menus & 0x7fffffff, 2) != 0;
  BOOL strip = current != nil && memcmp(name + 1, "Control", 7) == 0;

  if (!finder && !(strip && finderSince != nil))
    {
      finderSince = nil;
    }
  else if (finderSince == nil)
    {
      finderSince = [NSDate date];
    }
  up = finderSince != nil && -[finderSince timeIntervalSinceNow] > 10;
  return up;
}

- (void) stop
{
  if (![self running] || !up)
    {
      /* Mac OS is not listening yet, and the power key would upset it. */
      return;
    }
  BlueEmuSetPaused(0);
  /* The power key brings up Mac OS's shut down dialog. */
  Tap(PowerKey);
  [NSThread sleepForTimeInterval: 2.0];
  Tap(ReturnKey);
  for (int i = 0; i < 200 && BlueEmuRunning(); i++)
    {
      [NSThread sleepForTimeInterval: 0.1];
    }
  NSLog(@"Blue: the Mac %@", BlueEmuRunning() ? @"did not shut down" : @"has shut down");
}
@end
