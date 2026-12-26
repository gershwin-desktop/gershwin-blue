/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BluePreferences.h"

NSString * const BlueMenuBarMacOS = @"overlay";
NSString * const BlueMenuBarGershwin = @"native";

@implementation BluePreferences
{
  NSWindow *window;
  NSPopUpButton *choice;
}

- (void) build
{
  window = [[NSWindow alloc] initWithContentRect: NSMakeRect(0, 0, 340, 100)
                                       styleMask: NSTitledWindowMask
                                                  | NSClosableWindowMask
                                         backing: NSBackingStoreBuffered
                                           defer: NO];
  [window setTitle: @"Preferences"];
  [window setReleasedWhenClosed: NO];
  /* Above the overlay's menu, which would otherwise cover it. */
  [window setLevel: NSFloatingWindowLevel];

  NSTextField *label = [[NSTextField alloc]
                         initWithFrame: NSMakeRect(20, 58, 90, 22)];
  [label setStringValue: @"Menu bar:"];
  [label setBezeled: NO];
  [label setDrawsBackground: NO];
  [label setEditable: NO];
  [label setSelectable: NO];
  [[window contentView] addSubview: label];

  choice = [[NSPopUpButton alloc] initWithFrame: NSMakeRect(115, 58, 205, 22)
                                      pullsDown: NO];
  [choice addItemWithTitle: @"Blue Environment"];
  [choice addItemWithTitle: @"Gershwin"];
  [choice setTarget: self];
  [choice setAction: @selector(chosen:)];
  [[window contentView] addSubview: choice];

  /* With the Mac OS menu bar on screen there is no Gershwin menu to quit. */
  NSButton *quit = [[NSButton alloc] initWithFrame: NSMakeRect(220, 16, 100, 24)];
  [quit setTitle: @"Quit Blue"];
  [quit setTarget: NSApp];
  [quit setAction: @selector(terminate:)];
  [[window contentView] addSubview: quit];
  NSButton *screen = [[NSButton alloc]
                       initWithFrame: NSMakeRect(20, 16, 180, 24)];
  [screen setTitle: @"Show Blue Environment"];
  [screen setTarget: self];
  [screen setAction: @selector(screen:)];
  [[window contentView] addSubview: screen];
  [window center];
}

- (void) show: (NSString *)kind
{
  if (window == nil)
    {
      [self build];
    }
  [choice selectItemAtIndex: [kind isEqualToString: BlueMenuBarGershwin] ? 1 : 0];
  [NSApp activateIgnoringOtherApps: YES];
  [window makeKeyAndOrderFront: nil];
}

- (void) screen: (id)sender
{
  [_delegate showScreen];
}

- (void) chosen: (id)sender
{
  [_delegate useMenuBar: [choice indexOfSelectedItem] == 1
                           ? BlueMenuBarGershwin : BlueMenuBarMacOS];
}

@end
