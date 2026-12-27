/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

#import "BlueIdle.h"
#import "BlueBackends.h"

NSString * const BluePauseDefault = @"BluePauseWhenIdle";
static NSString * const AfterDefault = @"BluePauseAfterSeconds";

@implementation BlueIdle
{
  NSTimer *timer;
  NSDate *since;
  BOOL paused;
  BOOL (^busy)(void);
}

- (instancetype) initWithBusyCheck: (BOOL (^)(void))check
{
  if ((self = [super init]))
    {
      busy = check;
      [[NSUserDefaults standardUserDefaults] registerDefaults:
        @{ BluePauseDefault: @YES, AfterDefault: @300 }];
      timer = [NSTimer scheduledTimerWithTimeInterval: 1 target: self
        selector: @selector(tick:) userInfo: nil repeats: YES];
      for (NSString *name in @[ NSApplicationWillBecomeActiveNotification,
                                NSWindowDidBecomeKeyNotification ])
        {
          [[NSNotificationCenter defaultCenter] addObserver: self
            selector: @selector(used:) name: name object: nil];
        }
    }
  return self;
}

- (void) wake
{
  since = nil;
  if (paused)
    {
      paused = NO;
      blueEmu->SetPaused(0);
      NSLog(@"Blue: resumed");
    }
}

- (BOOL) paused
{
  return paused;
}

- (void) used: (NSNotification *)note
{
  [self wake];
}

- (void) tick: (NSTimer *)t
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

  if (![defaults boolForKey: BluePauseDefault] || [NSApp isActive] || busy()
      || (!paused && blueEmu->Busy && blueEmu->Busy()))
    {
      [self wake];
      return;
    }
  if (since == nil)
    {
      since = [NSDate date];
    }
  if (!paused
      && -[since timeIntervalSinceNow] >= [defaults integerForKey: AfterDefault])
    {
      paused = YES;
      blueEmu->SetPaused(1);
      NSLog(@"Blue: paused, as it is not in use");
    }
}

- (void) stop
{
  [timer invalidate];
  [[NSNotificationCenter defaultCenter] removeObserver: self];
}
@end
