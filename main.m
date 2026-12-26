/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import <AppKit/AppKit.h>

#import "BlueDownload.h"
#import "BlueClipboard.h"
#import "BlueEmulator.h"
#import "BlueFiles.h"
#import "BlueNativeMenuBar.h"
#import "BlueOverlayMenuBar.h"
#import "BluePreferences.h"
#import "BlueScreenView.h"
#import "BlueStartup.h"
#import "BlueWindows.h"
#import "Emulator/BlueEmu.h"

#include <signal.h>
#include <unistd.h>

static NSString * const BlueMenuBarDefault = @"BlueMenuBar";
static NSString * const BlueBootTimeDefault = @"BlueBootSeconds";

@interface BlueController : NSObject <BluePreferencesDelegate>
@end

@implementation BlueController
{
  id<BlueMenuBar> menuBar;
  BluePreferences *preferences;
  NSString *kind;
  BlueDownload *download;
  BlueEmulator *emulator;
  BlueStartup *startup;
  NSTimer *bootTimer;
  NSDate *bootStart;
  NSWindow *screenWindow;
  BlueWindows *windows;
  BOOL ready;
}

- (void) useMenuBar: (NSString *)newKind
{
  if ([newKind isEqualToString: kind])
    {
      return;
    }
  [menuBar stop];
  kind = newKind;
  [[NSUserDefaults standardUserDefaults] setObject: kind
                                            forKey: BlueMenuBarDefault];
  if ([kind isEqualToString: BlueMenuBarGershwin])
    {
      menuBar = [[BlueNativeMenuBar alloc] initWithPreferencesTarget: self];
    }
  else
    {
      menuBar = [[BlueOverlayMenuBar alloc] init];
    }
  [menuBar start];
}

/* The action of Blue's "Preferences..." menu item, and of a secondary click
   on the Mac OS menu bar, where there is no Blue menu. */
- (void) showPreferences: (id)sender
{
  if (ready)
    {
      [preferences show: kind];
    }
}

- (void) showScreen
{
  if (screenWindow == nil)
    {
      NSSize host = [[NSScreen mainScreen] frame].size;

      screenWindow = [[NSWindow alloc]
        initWithContentRect: NSMakeRect(0, 0, host.width * 0.75,
                                        host.height * 0.75)
                  styleMask: NSTitledWindowMask | NSClosableWindowMask
                    backing: NSBackingStoreBuffered
                      defer: NO];
      [screenWindow setTitle: @"Blue Environment"];
      [screenWindow setReleasedWhenClosed: NO];
      BlueScreenView *view = [[BlueScreenView alloc]
        initWithFrame: [[screenWindow contentView] bounds]];
      [screenWindow setContentView: view];
      [screenWindow center];
      [view start];
    }
  [screenWindow makeKeyAndOrderFront: nil];
}

- (void) fail: (NSString *)why
{
  [startup close];
  NSRunAlertPanel(@"The Blue Environment could not start", @"%@", @"Quit", nil, nil, why);
  [NSApp terminate: nil];
}

- (void) started
{
  NSString *stored = [[NSUserDefaults standardUserDefaults]
                       stringForKey: BlueMenuBarDefault];

  ready = YES;
  [self useMenuBar: [stored isEqualToString: BlueMenuBarGershwin]
                      ? BlueMenuBarGershwin : BlueMenuBarMacOS];
  [startup close];
}

/* A file for the Mac, from the file manager or dropped on Blue's icon. */
- (BOOL) application: (NSApplication *)app openFile: (NSString *)path
{
  BlueEmuSetPaused(0);
  return BlueFilesOpen(path);
}

/* Once the guest has shut itself down there is nothing left to show. */
- (void) watchTick: (NSTimer *)tick
{
  if (![emulator running])
    {
      [tick invalidate];
      [NSApp terminate: nil];
      return;
    }
  BlueClipboardSync();
}

/* The startup window closing leaves Blue with its menus only. */
- (BOOL) applicationShouldTerminateAfterLastWindowClosed: (NSApplication *)app
{
  return NO;
}

- (void) bootTick: (NSTimer *)tick
{
  NSTimeInterval seconds = -[bootStart timeIntervalSinceNow];
  double usual = [[NSUserDefaults standardUserDefaults]
                   doubleForKey: BlueBootTimeDefault] ?: 60;

  if (![emulator running])
    {
      [tick invalidate];
      [self fail: @"The emulator stopped."];
      return;
    }
  [startup show: @"Starting the Blue Environment..." fraction: MIN(seconds / usual, 0.95)];
  if ([emulator booted])
    {
      [tick invalidate];
      [[NSUserDefaults standardUserDefaults] setDouble: seconds
                                                forKey: BlueBootTimeDefault];
      [self started];
      [NSTimer scheduledTimerWithTimeInterval: 0.3 target: self
        selector: @selector(watchTick:) userInfo: nil repeats: YES];
    }
}

- (void) boot
{
  NSString *error = [emulator start];

  if (error != nil)
    {
      [self fail: error];
      return;
    }
  /* Also while starting: the Mac may have something to ask. */
  windows = [[BlueWindows alloc] init];
  [windows start];
  bootStart = [NSDate date];
  bootTimer = [NSTimer scheduledTimerWithTimeInterval: 0.5 target: self
    selector: @selector(bootTick:) userInfo: nil repeats: YES];
}

- (void) stopStartup: (id)sender
{
  [download stop];
  [bootTimer invalidate];
  [NSApp terminate: nil];
}

- (void) applicationDidFinishLaunching: (NSNotification *)note
{
  NSString *folder = [[NSSearchPathForDirectoriesInDomains(
    NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject]
    stringByAppendingPathComponent: @"Blue"];

  preferences = [[BluePreferences alloc] init];
  [preferences setDelegate: self];

  download = [[BlueDownload alloc] initWithFolder: folder];
  emulator = [[BlueEmulator alloc] initWithFolder: folder];
  startup = [[BlueStartup alloc] initWithTarget: self
                                           stop: @selector(stopStartup:)];
  if ([download needed] == NO)
    {
      [self boot];
      return;
    }
  [NSApp activateIgnoringOtherApps: YES];
  if (NSRunAlertPanel(@"Set up the Blue Environment?",
        @"It needs a Mac OS ROM and a Mac OS 9 disk, which are not on "
        @"this computer. Blue can download them from Infinite Mac "
        @"(about 76 MB, 202 MB once unpacked).",
        @"Download", @"Quit", nil) != NSAlertDefaultReturn)
    {
      [NSApp terminate: nil];
      return;
    }
  BlueStartup *window = startup;
  __weak BlueController *weakSelf = self;
  [download start: ^(NSString *status, double fraction) {
      [window show: status fraction: fraction];
    } done: ^(NSString *error) {
      if (error != nil)
        {
          [weakSelf fail: error];
          return;
        }
      [weakSelf boot];
    }];
}

- (void) applicationWillTerminate: (NSNotification *)note
{
  NSLog(@"Blue: quitting");
  [download stop];
  [menuBar stop];
  [windows stop];
  [emulator stop];
  if ([emulator running])
    {
      /* Its thread must not see the program being taken apart. */
      [[NSUserDefaults standardUserDefaults] synchronize];
      _exit(0);
    }
}
@end

int main(int argc, const char **argv)
{
  @autoreleasepool
    {
      /* A stopped emulator must not take Blue with it. */
      signal(SIGPIPE, SIG_IGN);
      [NSApplication sharedApplication];
      BlueController *controller = [[BlueController alloc] init];
      [NSApp setDelegate: (id)controller];
      [NSApp run];
    }
  return 0;
}
