/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Stands in the Dock for one program running in the guest.  Blue makes a
 * bundle for it around a copy of this tool (BlueStandIns.m), with that
 * program's name and icon, and runs it with pipes: "quit" is written to Blue
 * when the Dock asks for that, and the end of the input says that the program
 * or Blue is gone.  It has no windows.
 */

#import <AppKit/AppKit.h>

static BOOL over;

static void Tell(NSString *what)
{
  NSData *line = [[what stringByAppendingString: @"\n"]
                   dataUsingEncoding: NSASCIIStringEncoding];

  @try
    {
      [[NSFileHandle fileHandleWithStandardOutput] writeData: line];
    }
  @catch (NSException *e)
    {
      /* Blue has gone; the end of the input follows. */
    }
}

@interface StandIn : NSObject <NSApplicationDelegate>
@end

@implementation StandIn
- (void) applicationDidFinishLaunching: (NSNotification *)note
{
  NSFileHandle *input = [NSFileHandle fileHandleWithStandardInput];

  [[NSNotificationCenter defaultCenter] addObserver: self
    selector: @selector(heard:)
        name: NSFileHandleReadCompletionNotification object: input];
  [input readInBackgroundAndNotify];
}

- (void) heard: (NSNotification *)note
{
  if ([[[note userInfo] objectForKey: NSFileHandleNotificationDataItem]
        length] == 0)
    {
      over = YES;
      [NSApp terminate: nil];
      return;
    }
  [[note object] readInBackgroundAndNotify];
}

- (NSApplicationTerminateReply) applicationShouldTerminate: (NSApplication *)app
{
  if (!over)
    {
      Tell(@"quit");
    }
  return NSTerminateNow;
}
@end

int main(int argc, const char **argv)
{
  @autoreleasepool
    {
      /* Kept in the Dock and clicked without Blue: there is nothing to
         stand for, so Blue is what to start. */
      if (getenv("BLUE_STAND_IN") == NULL)
        {
          [[NSWorkspace sharedWorkspace] launchApplication: @"Blue"];
          return 0;
        }
      NSApplication *app = [NSApplication sharedApplication];
      StandIn *delegate = [[StandIn alloc] init];
      NSMenu *menu = [[NSMenu alloc] init];

      [menu addItemWithTitle: @"Quit" action: @selector(terminate:)
               keyEquivalent: @"q"];
      [app setMainMenu: menu];
      [app setDelegate: delegate];
      [app run];
    }
  return 0;
}
