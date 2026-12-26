/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueEmulator.h"
#import "BlueGuest.h"

/* Mac key codes. */
enum { ReturnKey = 36, PowerKey = 127 };

@implementation BlueEmulator
{
  NSString *folder;
  NSTask *task;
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

/* The "BlueEmulator" default, a copy inside Blue, or one on PATH. */
- (NSString *) program
{
  NSFileManager *files = [NSFileManager defaultManager];
  NSMutableArray *places = [NSMutableArray array];
  NSString *set = [[NSUserDefaults standardUserDefaults]
                    stringForKey: @"BlueEmulator"];
  NSString *own = [[NSBundle mainBundle] pathForResource: @"SheepRazor"
                                                  ofType: nil];

  if (set != nil)
    {
      [places addObject: set];
    }
  if (own != nil)
    {
      [places addObject: own];
    }
  NSString *path = [[[NSProcessInfo processInfo] environment]
                     objectForKey: @"PATH"];
  for (NSString *dir in [path componentsSeparatedByString: @":"])
    {
      [places addObject: [dir stringByAppendingPathComponent: @"SheepRazor"]];
    }
  for (NSString *place in places)
    {
      if ([files isExecutableFileAtPath: place])
        {
          return place;
        }
    }
  return nil;
}

- (NSString *) start
{
  NSString *program = [self program];
  NSString *shared = [NSHomeDirectory()
                       stringByAppendingPathComponent: @"Blue Environment Shared"];
  NSString *vm = [folder stringByAppendingPathComponent: @"vm.sheepvm"];
  NSSize screen = [[NSScreen mainScreen] frame].size;
  NSFileManager *files = [NSFileManager defaultManager];

  if (program == nil)
    {
      return @"Blue needs the SheepRazor emulator, which is not installed.";
    }
  [files createDirectoryAtPath: vm withIntermediateDirectories: YES
                    attributes: nil error: NULL];
  [files createDirectoryAtPath: shared withIntermediateDirectories: YES
                    attributes: nil error: NULL];
  NSString *prefs = [NSString stringWithFormat:
    @"rom %@\ndisk %@\nextfs %@\nramsize 134217728\nscreen win/%d/%d\n"
    @"nogui true\nnosound true\nnocdrom true\ntestctl 5999\n",
    [folder stringByAppendingPathComponent: @"Mac OS ROM"],
    [folder stringByAppendingPathComponent: @"Mac OS.dsk"],
    shared, (int)screen.width, (int)screen.height];
  if (![prefs writeToFile: [vm stringByAppendingPathComponent: @"prefs"]
               atomically: YES encoding: NSUTF8StringEncoding error: NULL])
    {
      return @"Blue could not write the emulator's settings.";
    }

  NSMutableDictionary *env = [[[NSProcessInfo processInfo] environment]
                               mutableCopy];
  /* Blue shows the Mac's screen itself. */
  [env setObject: @"offscreen" forKey: @"SDL_VIDEO_DRIVER"];
  task = [[NSTask alloc] init];
  [task setLaunchPath: program];
  [task setArguments: @[ vm ]];
  [task setEnvironment: env];
  [task setCurrentDirectoryPath: vm];
  [task launch];
  return nil;
}

- (BOOL) running
{
  return [task isRunning];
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
  if (![task isRunning])
    {
      return;
    }
  if (!up)
    {
      /* Mac OS is not listening yet, and the power key would upset it. */
      [task terminate];
      return;
    }
  /* The power key brings up Mac OS's shut down dialog. */
  BlueGuestCommand([NSString stringWithFormat: @"key %d", PowerKey]);
  [NSThread sleepForTimeInterval: 2.0];
  BlueGuestCommand([NSString stringWithFormat: @"key %d", ReturnKey]);
  for (int i = 0; i < 200 && [task isRunning]; i++)
    {
      [NSThread sleepForTimeInterval: 0.1];
    }
  if ([task isRunning])
    {
      [task terminate];
    }
}
@end
