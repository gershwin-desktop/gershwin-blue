/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The backend around Executor 2000, which reimplements the classic system
 * rather than running one: it needs no ROM and no disk, and its guest is one
 * screen.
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
  return YES;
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
  /* Blue shows the guest's screen at its own size in a window, so leave the
     window some of the host's screen. */
  BlueExecutorConfigure([program fileSystemRepresentation],
                        [shared fileSystemRepresentation],
                        MAX((int)(screen.width * 0.75), 512),
                        MAX((int)(screen.height * 0.75), 342));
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
