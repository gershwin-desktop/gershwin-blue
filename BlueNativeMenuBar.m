/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import "BlueNativeMenuBar.h"
#import "BlueGuestMenus.h"
#import "BlueWindows.h"

@implementation BlueNativeMenuBar
{
  NSArray *menus;
  NSWindow *window;
  NSTimer *timer;
  __weak id preferencesTarget;
}

- (instancetype) initWithPreferencesTarget: (id)target
{
  if ((self = [super init]))
    {
      preferencesTarget = target;
    }
  return self;
}

/* A new main menu holding Blue's own; the Mac menus go after it. */
- (NSMenu *) mainMenu
{
  NSMenu *main = [[NSMenu alloc] initWithTitle: @"Blue"];
  NSMenu *blue = [[NSMenu alloc] initWithTitle: @"Blue"];
  NSMenuItem *item;

  item = (NSMenuItem *)[blue addItemWithTitle: @"Preferences..."
                                       action: @selector(showPreferences:)
                                keyEquivalent: @","];
  [item setTarget: preferencesTarget];
  item = (NSMenuItem *)[blue addItemWithTitle: @"Disks and CDs..."
                                       action: @selector(showLibrary:)
                                keyEquivalent: @""];
  [item setTarget: preferencesTarget];
  item = (NSMenuItem *)[blue addItemWithTitle: @"Show Blue Menu Bar"
                                       action: @selector(useBlueMenuBar:)
                                keyEquivalent: @""];
  [item setTarget: preferencesTarget];
  [blue addItemWithTitle: @"Quit" action: @selector(terminate:)
           keyEquivalent: @"q"];
  [main setSubmenu: blue
           forItem: [main addItemWithTitle: @"Blue" action: NULL
                             keyEquivalent: @""]];
  return main;
}

- (void) start
{
  /* Menu shows the menus of the front window. */
  window = [[NSWindow alloc] initWithContentRect: NSMakeRect(60, 80, 320, 90)
                                       styleMask: NSTitledWindowMask
                                         backing: NSBackingStoreBuffered
                                           defer: NO];
  [window setTitle: @"Blue"];
  [window setReleasedWhenClosed: NO];
  [NSApp activateIgnoringOtherApps: YES];
  [NSApp setMainMenu: [self mainMenu]];
  [self nativeTick: nil];
  timer = [NSTimer scheduledTimerWithTimeInterval: 0.1 target: self
    selector: @selector(nativeTick:) userInfo: nil repeats: YES];
}

- (void) stop
{
  [timer invalidate];
  [NSApp setMainMenu: [self mainMenu]];
  [window close];
}

- (void) choose: (NSMenuItem *)sender
{
  NSDictionary *choice = [sender representedObject];
  BOOL ok = BlueGuestChooseItem([[choice objectForKey: @"left"] intValue],
                                [choice objectForKey: @"path"]);

  NSLog(@"chose %@ > %@: %@", [[sender menu] title], [sender title],
        ok ? @"done" : @"not found");
}

/* A Mac menu, or submenu, as a GNUstep one.  "path" leads to it from the
   menu of the menu bar at "left". */
- (NSMenu *) menu: (NSDictionary *)d title: (NSString *)title
             left: (NSNumber *)left path: (NSArray *)path
{
  NSMenu *sub = [[NSMenu alloc] initWithTitle: title];
  unsigned n = 0;

  [sub setAutoenablesItems: NO];
  for (NSDictionary *i in [d objectForKey: @"items"])
    {
      n++;
      if ([[i objectForKey: @"title"] hasPrefix: @"-"])
        {
          [sub addItem: (id<NSMenuItem>)[NSMenuItem separatorItem]];
          continue;
        }

      NSArray *here = [path arrayByAddingObject: @[ [d objectForKey: @"id"], @(n) ]];
      NSDictionary *under = [i objectForKey: @"submenu"];
      NSMenuItem *item = (NSMenuItem *)[sub addItemWithTitle: [i objectForKey: @"title"]
                                        action: under ? NULL : @selector(choose:)
                                 keyEquivalent: [i objectForKey: @"key"]];

      [item setEnabled: [[i objectForKey: @"enabled"] boolValue]];
      [item setState: [[i objectForKey: @"checked"] boolValue]
                        ? NSOnState : NSOffState];
      if (under)
        {
          [sub setSubmenu: [self menu: under title: [i objectForKey: @"title"]
                                 left: left path: here]
                  forItem: item];
        }
      else
        {
          [item setTarget: self];
          [item setRepresentedObject: @{ @"left": left, @"path": here }];
        }
    }
  return sub;
}

- (void) nativeTick: (NSTimer *)tick
{
  /* A stand-in while the Mac has no window of its own on screen. */
  if (BlueWindowsCount() > 0)
    {
      [window orderOut: nil];
    }
  else if (![window isVisible])
    {
      [window makeKeyAndOrderFront: nil];
    }

  NSArray *now = BlueGuestReadMenus();

  if ([now count] == 0 || [now isEqual: menus])
    {
      return;
    }
  menus = now;

  NSMenu *main = [self mainMenu];

  for (unsigned m = 0; m < [menus count]; m++)
    {
      NSDictionary *d = [menus objectAtIndex: m];
      NSString *title = [d objectForKey: @"title"];

      /* The Application menu (negative id) has no place here. */
      if ([[d objectForKey: @"id"] intValue] < 0 && [[d objectForKey: @"id"] intValue] != -16490)
        {
          continue;
        }
      /* Nor has the Apple menu: Gershwin's own system menu is in its place. */
      if ([title isEqualToString: @"\x14"])
        {
          continue;
        }
      [main setSubmenu: [self menu: d title: title
                              left: [d objectForKey: @"left"] path: @[]]
               forItem: [main addItemWithTitle: title action: NULL
                                 keyEquivalent: @""]];
    }
  [NSApp setMainMenu: main];
}

@end
