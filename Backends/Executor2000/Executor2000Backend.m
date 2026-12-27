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
