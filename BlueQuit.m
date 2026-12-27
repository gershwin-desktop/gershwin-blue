/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

#import "BlueQuit.h"
#import "BlueBackends.h"
#import "BlueWindows.h"

@implementation BlueQuit
{
  BlueWindows *windows;
  NSTimer *timer;
  uint64_t asked;
  void (^done)(void);
}

- (instancetype) initWithWindows: (BlueWindows *)shown
{
  if ((self = [super init]))
    {
      windows = shown;
    }
  return self;
}

- (void) next: (NSTimer *)t
{
  static BlueEmuApp apps[BlueEmuAppMax];
  int n = blueEmu->Apps && blueEmu->Running()
    ? blueEmu->Apps(apps, BlueEmuAppMax) : 0;
  const BlueEmuApp *first = NULL;

  for (int i = 0; i < n; i++)
    {
      if (apps[i].finder)
        {
          continue;
        }
      if (apps[i].id == asked)
        {
          return;
        }
      if (first == NULL)
        {
          first = &apps[i];
        }
    }
  if (first == NULL)
    {
      void (^then)(void) = done;

      [self stop];
      then();
      return;
    }
  asked = first->id;
  [NSApp activateIgnoringOtherApps: YES];
  blueEmu->FrontApp(asked);
  [windows raiseProgram: [NSString stringWithCString: first->name
                             encoding: NSMacOSRomanStringEncoding]];
  blueEmu->QuitApp(asked);
}

- (void) start: (void (^)(void))then
{
  [self stop];
  done = [then copy];
  timer = [NSTimer scheduledTimerWithTimeInterval: 0.5 target: self
    selector: @selector(next:) userInfo: nil repeats: YES];
  [self next: timer];
}

- (void) stop
{
  [timer invalidate];
  timer = nil;
  asked = 0;
  done = nil;
}
@end
