/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

#import "BlueWatchdog.h"
#import "BlueBackends.h"
#import "BlueGuest.h"
#import "BlueLog.h"

/* Seconds without a heartbeat before asking. */
static NSString * const AfterDefault = @"BlueHangSeconds";

@implementation BlueWatchdog
{
  NSTimer *timer;
  uint32_t last;
  /* Counted in ticks, so that a computer that slept does not count. */
  NSInteger still, patience;
  BOOL (^quiet)(void);
  void (^restart)(void);
}

- (instancetype) initWithQuietCheck: (BOOL (^)(void))check
                            restart: (void (^)(void))again
{
  if ((self = [super init]))
    {
      quiet = [check copy];
      restart = [again copy];
      [[NSUserDefaults standardUserDefaults] registerDefaults:
        @{ AfterDefault: @30 }];
      patience = [[NSUserDefaults standardUserDefaults]
                   integerForKey: AfterDefault];
      timer = [NSTimer scheduledTimerWithTimeInterval: 1 target: self
        selector: @selector(tick:) userInfo: nil repeats: YES];
    }
  return self;
}

- (void) tick: (NSTimer *)t
{
  uint32_t beat = blueEmu->Heartbeat ? blueEmu->Heartbeat() : 0;

  /* 0: this emulator has none, or the guest has not got that far.  A button
     held down keeps a menu open, during which no events are fetched. */
  if (beat == 0 || beat != last || patience <= 0 || !blueEmu->Running()
      || (NSEvent.pressedMouseButtons & 1) || quiet())
    {
      last = beat;
      still = 0;
      return;
    }
  if (++still < patience)
    {
      return;
    }
  still = 0;
  [NSApp activateIgnoringOtherApps: YES];
  NSInteger answer = NSRunAlertPanel(
    NSLocalizedString(@"The Blue Environment is not responding", @""), @"%@",
    NSLocalizedString(@"Wait", @""), NSLocalizedString(@"Force Restart", @""),
    NSLocalizedString(@"Show Log", @""),
    NSLocalizedString(@"A program in it may be busy, or it has stopped "
                      @"working. If you force a restart, changes that are not "
                      @"saved in its programs are lost.", @""));

  if (answer == NSAlertAlternateReturn && blueEmu->Heartbeat() == last)
    {
      [self stop];
      restart();
      return;
    }
  if (answer == NSAlertOtherReturn)
    {
      BlueLogShow();
    }
  /* Ask less and less often of someone who chooses to wait. */
  patience *= 2;
}

- (void) stop
{
  [timer invalidate];
}
@end
