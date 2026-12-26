/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import "BluePreferences.h"

#import "BlueBackends.h"

#include <X11/Xlib.h>

NSString * const BlueMenuBarMacOS = @"overlay";
NSString * const BlueMenuBarGershwin = @"native";

@implementation BluePreferences
{
  NSWindow *window;
  NSPopUpButton *choice;
  NSPopUpButton *which;
}

- (void) build
{
  window = [[NSWindow alloc] initWithContentRect: NSMakeRect(0, 0, 340, [BlueBackendNames() count] > 1 ? 164 : 132)
                                       styleMask: NSTitledWindowMask
                                                  | NSClosableWindowMask
                                         backing: NSBackingStoreBuffered
                                           defer: NO];
  [window setTitle: @"Preferences"];
  [window setReleasedWhenClosed: NO];
  /* Guest windows stay below it: BlueWindows looks for the level. */
  [window setLevel: NSFloatingWindowLevel];

  NSTextField *label = [[NSTextField alloc]
                         initWithFrame: NSMakeRect(20, 90, 90, 22)];
  [label setStringValue: @"Menu bar:"];
  [label setBezeled: NO];
  [label setDrawsBackground: NO];
  [label setEditable: NO];
  [label setSelectable: NO];
  [[window contentView] addSubview: label];

  choice = [[NSPopUpButton alloc] initWithFrame: NSMakeRect(115, 90, 205, 22)
                                      pullsDown: NO];
  [choice addItemWithTitle: @"Blue Environment"];
  [choice addItemWithTitle: @"Gershwin"];
  [choice setTarget: self];
  [choice setAction: @selector(chosen:)];
  [[window contentView] addSubview: choice];

  /* Only when there is a choice of backends to build into Blue. */
  if ([BlueBackendNames() count] > 1)
    {
      NSTextField *title = [[NSTextField alloc]
                             initWithFrame: NSMakeRect(20, 124, 90, 22)];
      [title setStringValue: @"Backend:"];
      [title setBezeled: NO];
      [title setDrawsBackground: NO];
      [title setEditable: NO];
      [title setSelectable: NO];
      [[window contentView] addSubview: title];
      which = [[NSPopUpButton alloc]
                initWithFrame: NSMakeRect(115, 124, 205, 22) pullsDown: NO];
      [which addItemsWithTitles: BlueBackendNames()];
      [which selectItemWithTitle: [[NSUserDefaults standardUserDefaults]
                                    stringForKey: BlueBackendDefault]
                                    ?: @"SheepRazor"];
      [which setToolTip: @"Used from the next start of Blue."];
      [which setTarget: self];
      [which setAction: @selector(backend:)];
      [[window contentView] addSubview: which];
    }

  /* A suspended Mac takes no processor time. */
  NSButton *suspend = [[NSButton alloc] initWithFrame: NSMakeRect(20, 52, 180, 24)];
  [suspend setButtonType: NSSwitchButton];
  [suspend setTitle: @"Suspend"];
  [suspend setTarget: self];
  [suspend setAction: @selector(suspend:)];
  [[window contentView] addSubview: suspend];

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
  [self standApart];
  [window makeKeyAndOrderFront: nil];
}

/* A press in a window makes the window manager raise the other undecorated
   windows of the same process, which here are the guest's: they would cover
   this one and take the click.  Without a process ID it is left alone. */
- (void) standApart
{
  Display *dpy = XOpenDisplay(NULL);

  if (dpy == NULL)
    {
      return;
    }
  XDeleteProperty(dpy, (Window)(uintptr_t)[window windowRef],
                  XInternAtom(dpy, "_NET_WM_PID", False));
  XCloseDisplay(dpy);
}

- (void) backend: (id)sender
{
  [[NSUserDefaults standardUserDefaults] setObject: [sender titleOfSelectedItem]
                                            forKey: BlueBackendDefault];
}

- (void) suspend: (id)sender
{
  blueEmu->SetPaused([sender state] == NSOnState);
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
