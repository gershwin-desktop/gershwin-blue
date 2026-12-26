/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueNativeMenuBar.h"
#import "BlueGuestMenus.h"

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
  [window makeKeyAndOrderFront: nil];
  [window setReleasedWhenClosed: NO];
  [NSApp activateIgnoringOtherApps: YES];
  [NSApp setMainMenu: [self mainMenu]];
  [self nativeTick: nil];
  timer = [NSTimer scheduledTimerWithTimeInterval: 2.0 target: self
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
  NSDictionary *menu = [menus objectAtIndex: [sender tag] / 1000];
  int item = [sender tag] % 1000;
  BOOL ok = BlueGuestChooseItem([[menu objectForKey: @"id"] intValue],
                            [[menu objectForKey: @"left"] intValue], item);

  NSLog(@"chose %@ > %@: %@", [menu objectForKey: @"title"], [sender title],
        ok ? @"done" : @"not found");
}

- (void) nativeTick: (NSTimer *)tick
{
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
      unsigned n = 0;

      /* The Application menu (negative id) has no place here. */
      if ([[d objectForKey: @"id"] intValue] < 0 && [[d objectForKey: @"id"] intValue] != -16490)
        {
          continue;
        }
      if ([title isEqualToString: @"\x14"])
        {
          title = @"Apple";
        }
      NSMenu *sub = [[NSMenu alloc] initWithTitle: title];
      [sub setAutoenablesItems: NO];
      for (NSDictionary *i in [d objectForKey: @"items"])
        {
          n++;
          if ([[i objectForKey: @"title"] hasPrefix: @"-"])
            {
              [sub addItem: (id<NSMenuItem>)[NSMenuItem separatorItem]];
              continue;
            }
          NSMenuItem *item = (NSMenuItem *)[sub addItemWithTitle: [i objectForKey: @"title"]
                                            action: @selector(choose:)
                                     keyEquivalent: [i objectForKey: @"key"]];
          [item setTarget: self];
          [item setTag: m * 1000 + n];
          [item setEnabled: [[i objectForKey: @"enabled"] boolValue]];
        }
      [main setSubmenu: sub forItem: [main addItemWithTitle: title
                                                     action: NULL keyEquivalent: @""]];
    }
  [NSApp setMainMenu: main];
}

@end
