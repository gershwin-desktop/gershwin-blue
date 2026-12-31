/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The backend around MacPhoenix's Executor, which reimplements the classic
 * system, 68k and PowerPC, rather than running one: it needs no ROM.  On its
 * own system it needs no download either.  It can also run the System and
 * Finder of a System 7.5.5 disk, whose outline fonts it draws, with the
 * controls, at the screen's own resolution.
 */

#import "BlueBackend.h"

/* The same disk the Basilisk II backend fetches. */
static NSString * const AppleSystem = @"Executor with System 7.5.5";
static NSString * const AppleDisk = @"System 7.5.5.dsk";
static NSString * const AppleURL = @"https://raw.githubusercontent.com/"
  @"mihaip/infinite-mac/176bc6cf402a937a32606e3d37883fcfe68fde34/"
  @"Images/System%207.5.5%20HD.dsk";

@interface MacPhoenixExecutorBackend : NSObject <BlueBackend>
@end

@implementation MacPhoenixExecutorBackend
{
  const BlueEmuAPI *emu;
  NSDate *shownSince;
  int density;
  BOOL apple;
}

- (instancetype) init
{
  if ((self = [super init]))
    {
      emu = BlueEmuGetAPI();
      density = 1;
    }
  return self;
}

- (NSString *) name
{
  return @"MacPhoenix Executor";
}

- (const BlueEmuAPI *) emulator
{
  return emu;
}

- (NSArray *) systems
{
  return @[ @"Executor", AppleSystem ];
}

- (void) useSystem: (NSString *)system
{
  apple = [system isEqualToString: AppleSystem];
}

- (NSArray *) downloads
{
  if (!apple)
    {
      return @[];
    }
  return @[ @{ @"file": AppleDisk, @"what": @"disk", @"url": AppleURL,
     @"sha256":
       @"dff9fd33ff50b7d748fb6a5aab68c9ed67e9796c4714187726b63596a2445c26",
     @"size": @83886080 } ];
}

- (NSString *) downloadQuestion
{
  return @"It needs a System 7.5.5 disk, which is not on this computer. "
    @"Blue can download it from Infinite Mac (about 84 MB).";
}

- (void) useDensity: (int)pixels
{
  density = pixels;
}

- (BOOL) attachesDisksFolder
{
  return YES;
}

/* The disk images in the Disks folder that hold a Macintosh volume. */
- (NSArray *) diskImages: (NSString *)disks
{
  NSFileManager *files = [NSFileManager defaultManager];
  NSMutableArray *paths = [NSMutableArray array];

  [files createDirectoryAtPath: disks withIntermediateDirectories: YES
                    attributes: nil error: NULL];
  for (NSString *name in [[files contentsOfDirectoryAtPath: disks error: NULL]
                           sortedArrayUsingSelector: @selector(compare:)])
    {
      NSString *path = [disks stringByAppendingPathComponent: name];
      NSDictionary *file = [files attributesOfItemAtPath:
        [path stringByResolvingSymlinksInPath] error: NULL];

      if (![name hasPrefix: @"."]
          && [[file fileType] isEqualToString: NSFileTypeRegular]
          && [path rangeOfCharacterFromSet:
               [NSCharacterSet characterSetWithCharactersInString: @";\n"]].location
             == NSNotFound)
        {
          [paths addObject: path];
        }
    }
  return paths;
}

- (NSString *) startInFolder: (NSString *)folder shared: (NSString *)shared
                      drives: (NSArray *)drives screen: (NSSize)screen
{
  NSString *vm = [folder stringByAppendingPathComponent: @"vm"];

  [[NSFileManager defaultManager] createDirectoryAtPath: vm
    withIntermediateDirectories: YES attributes: nil error: NULL];

  NSMutableString *settings = [NSMutableString stringWithFormat:
    @"width %d\nheight %d\nscale %d\nram 256\nshared %@\nppc %d\n",
    (int)screen.width, (int)screen.height, density, shared,
    /* Fat programs run their PowerPC code unless told not to. */
    ![[NSUserDefaults standardUserDefaults] boolForKey: @"BlueExecutor68k"]];

  if (apple)
    {
      [settings appendFormat: @"system %@\n",
        [folder stringByAppendingPathComponent: AppleDisk]];
    }
  for (NSString *path in [self diskImages:
         [folder stringByAppendingPathComponent: @"Disks"]])
    {
      [settings appendFormat: @"disk %@\n", path];
    }
  if (![settings writeToFile: [vm stringByAppendingPathComponent: @"settings"]
                  atomically: YES encoding: NSUTF8StringEncoding error: NULL])
    {
      return @"The emulator's settings could not be written.";
    }
  if (!emu->Start([vm fileSystemRepresentation]))
    {
      return @"The emulator could not be started.";
    }
  return nil;
}

- (BOOL) booted
{
  if (shownSince == nil && emu->Serial() > 0)
    {
      shownSince = [NSDate date];
    }
  /* The Finder takes a moment longer to draw its desktop. */
  return shownSince != nil
    && -[shownSince timeIntervalSinceNow] > (apple ? 4 : 1);
}

- (void) askToShutDown
{
  /* Not a key: see the emulator. */
  emu->Key(0x100, 1);
}

- (void) shutDown
{
  [self askToShutDown];
  for (int i = 0; i < 100 && emu->Running(); i++)
    {
      [NSThread sleepForTimeInterval: 0.1];
    }
  if (emu->Running() && emu->Kill != NULL)
    {
      emu->Kill();
    }
}
@end
