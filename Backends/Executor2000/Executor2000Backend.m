/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The backend around Executor 2000, which reimplements the classic system
 * rather than running one: it needs no ROM and no disk.  Its windows are
 * shown one by one, or, with the BlueExecutorWholeScreen default set, its
 * screen in one window.
 */

#import "BlueBackend.h"
#include "client.h"

@interface Executor2000Backend : NSObject <BlueBackend>
@end

@implementation Executor2000Backend
{
  const BlueEmuAPI *emu;
  NSDate *shownSince;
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
  return @"Executor2000";
}

- (const BlueEmuAPI *) emulator
{
  return emu;
}

- (NSArray *) downloads
{
  return @[];
}

- (NSString *) downloadQuestion
{
  return @"";
}

- (BOOL) showsWholeScreen
{
  return [[NSUserDefaults standardUserDefaults]
           boolForKey: @"BlueExecutorWholeScreen"];
}

- (BOOL) readsMFS
{
  return NO;
}

/* The File Manager patched in keeps to Common/BlueReach.h. */
- (BOOL) sharesRoot
{
  return YES;
}

/*
 * Whether Executor can mount the file: a volume with the Macintosh's HFS, bare
 * or in a partition map.  It takes what is beyond a whole number of 512 byte
 * blocks for a header, which also covers DiskCopy 4.2 images without tags.
 */
static BOOL Mountable(NSString *path)
{
  NSFileHandle *file = [NSFileHandle fileHandleForReadingAtPath: path];
  unsigned long long size = [file seekToEndOfFile];

  if (size < 1536)
    {
      return NO;
    }
  [file seekToFileOffset: size % 512];
  NSData *data = [file readDataOfLength: 1536];
  const uint8_t *p = [data bytes];

  [file closeFile];
  return [data length] == 1536
    && ((p[1024] == 'B' && p[1025] == 'D')
        || (p[0] == 'E' && p[1] == 'R' && p[512] == 'P' && p[513] == 'M'));
}

/*
 * The guest has no way to take a disk from Blue while it runs, so the images
 * in the Disks folder are mounted when it starts, and written to where the
 * file may be written.  Their paths, with ':' between them.
 */
- (NSString *) diskImages: (NSString *)disks
{
  NSFileManager *files = [NSFileManager defaultManager];
  NSMutableArray *paths = [NSMutableArray array];

  [files createDirectoryAtPath: disks withIntermediateDirectories: YES
                    attributes: nil error: NULL];
  for (NSString *name in [[files contentsOfDirectoryAtPath: disks error: NULL]
                           sortedArrayUsingSelector: @selector(compare:)])
    {
      NSString *path = [disks stringByAppendingPathComponent: name];
      /* What it is, also when it is a link to somewhere else. */
      NSDictionary *file = [files attributesOfItemAtPath:
        [path stringByResolvingSymlinksInPath] error: NULL];

      if ([name hasPrefix: @"."]
          || ![[file fileType] isEqualToString: NSFileTypeRegular])
        {
          continue;
        }
      /* Executor splits its list at these. */
      if ([path rangeOfCharacterFromSet:
            [NSCharacterSet characterSetWithCharactersInString: @":;"]].location
          != NSNotFound || !Mountable(path))
        {
          NSLog(@"Blue: %@ cannot be mounted", name);
          continue;
        }
      NSLog(@"Blue: mounting %@", name);
      [paths addObject: path];
    }
  return [paths componentsJoinedByString: @":"];
}

- (BOOL) attachesDisksFolder
{
  return YES;
}

- (NSString *) startInFolder: (NSString *)folder shared: (NSString *)shared
                      drives: (NSArray *)drives screen: (NSSize)screen
{
  NSString *program = [[NSBundle bundleForClass: [self class]]
                        pathForResource: @"executor" ofType: nil];
  NSString *vm = [folder stringByAppendingPathComponent: @"vm"];

  if (program == nil)
    {
      return @"The Executor program is missing from Blue.";
    }
  [[NSFileManager defaultManager] createDirectoryAtPath: vm
    withIntermediateDirectories: YES attributes: nil error: NULL];
  /* A whole screen shown at its own size in a window leaves that window
     some of the host's screen. */
  CGFloat part = [self showsWholeScreen] ? 0.75 : 1;

  BlueExecutorConfigure([program fileSystemRepresentation],
                        [shared fileSystemRepresentation],
                        [[self diskImages:
                          [folder stringByAppendingPathComponent: @"Disks"]]
                          UTF8String],
                        MAX((int)(screen.width * part), 512),
                        MAX((int)(screen.height * part), 342));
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
  return shownSince != nil && -[shownSince timeIntervalSinceNow] > 1;
}

- (void) shutDown
{
  BlueExecutorQuit();
}
@end
