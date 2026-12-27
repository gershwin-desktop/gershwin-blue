/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueNativeMenuBar.h"
#import "BlueGuestMenus.h"
#import "BlueDiskImages.h"
#import "BlueInstances.h"
#import "BlueLibrary.h"
#import "BlueWindows.h"

#include <X11/Xlib.h>
#include <X11/extensions/shape.h>

/* Menu shows the menus of the front window, so the application needs one
   even when the Mac has none on screen.  It has nothing to show: a single
   point, with nothing of it drawn. */
@interface BlueMenuHolder : NSWindow
@end

@implementation BlueMenuHolder

- (BOOL) canBecomeKeyWindow
{
  return YES;
}

- (BOOL) canBecomeMainWindow
{
  return YES;
}

- (NSRect) constrainFrameRect: (NSRect)frame toScreen: (NSScreen *)screen
{
  return frame;
}

@end

/* An empty shape: not even the single point is drawn. */
static void Vanish(NSWindow *w)
{
  Display *d = XOpenDisplay(NULL);

  if (d)
    {
      XShapeCombineRectangles(d, (Window)(uintptr_t)[w windowRef],
                              ShapeBounding, 0, 0, NULL, 0, ShapeSet, Unsorted);
      XCloseDisplay(d);
    }
}

static void Line(NSMenu *menu)
{
  if ([menu numberOfItems] > 0
      && ![(NSMenuItem *)[menu itemAtIndex: [menu numberOfItems] - 1] isSeparatorItem])
    {
      [menu addItem: (id<NSMenuItem>)[NSMenuItem separatorItem]];
    }
}

@implementation BlueNativeMenuBar
{
  NSArray *menus;
  NSArray *volumes;     /* the names of the Mac's mounted disks */
  NSString *running;    /* which environments run, as the menu shows it */
  unsigned ticks;
  NSWindow *window;
  NSTimer *timer;
  __weak id preferencesTarget;
  NSString *front;          /* the application whose menus are shown */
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
  Line(blue);
  item = (NSMenuItem *)[blue addItemWithTitle: @"Disks and CDs..."
                                       action: @selector(showLibrary:)
                                keyEquivalent: @""];
  [item setTarget: preferencesTarget];
  /* With no Mac desktop on screen, this is the way to a disk's window. */
  if ([volumes count] > 0)
    {
      NSMenu *disks = [[NSMenu alloc] initWithTitle: @"Open Disk"];

      /* The exported menu is looked over once more after this menu bar is
         gone, and enabling these would ask their target, which is gone. */
      [disks setAutoenablesItems: NO];

      for (NSString *name in volumes)
        {
          item = (NSMenuItem *)[disks addItemWithTitle: name
                                                action: @selector(openDisk:)
                                         keyEquivalent: @""];
          [item setTarget: self];
        }
      [blue setSubmenu: disks
               forItem: [blue addItemWithTitle: @"Open Disk" action: NULL
                                 keyEquivalent: @""]];
    }
  BlueDiskImagesMenu(blue);
  Line(blue);
  BlueInstancesAddMenu(blue);
  if ([preferencesTarget respondsToSelector: @selector(addViewMenuTo:)])
    {
      [preferencesTarget performSelector: @selector(addViewMenuTo:)
                              withObject: blue];
    }
  Line(blue);
  item = (NSMenuItem *)[blue addItemWithTitle: @"Show Blue Menu Bar"
                                       action: @selector(useBlueMenuBar:)
                                keyEquivalent: @""];
  [item setTarget: preferencesTarget];
  Line(blue);
  /* No Command-Q: it quits the Mac application. */
  [blue addItemWithTitle: @"Quit Blue" action: @selector(terminate:)
           keyEquivalent: @""];
  [main setSubmenu: blue
           forItem: [main addItemWithTitle: @"Blue" action: NULL
                             keyEquivalent: @""]];
  return main;
}

- (void) start
{
  window = [[BlueMenuHolder alloc] initWithContentRect: NSMakeRect(-10, -10, 1, 1)
                                             styleMask: NSBorderlessWindowMask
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

/* Built anew at the next tick, for what has changed in Blue's own menu. */
- (void) refresh
{
  menus = nil;
}

- (void) openDisk: (NSMenuItem *)sender
{
  BlueLibraryOpenVolume([sender title]);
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

/* One item of a Mac menu as a GNUstep one, added to "menu". */
- (NSMenuItem *) addItem: (NSDictionary *)i number: (unsigned)n
                      of: (NSDictionary *)d left: (NSNumber *)left
                      to: (NSMenu *)menu title: (NSString *)title
{
  NSArray *path = @[ @[ [d objectForKey: @"id"], @(n) ] ];
  NSMenuItem *item = (NSMenuItem *)[menu addItemWithTitle: title
    action: @selector(choose:) keyEquivalent: [i objectForKey: @"key"]];

  [item setEnabled: [[i objectForKey: @"enabled"] boolValue]];
  [item setTarget: self];
  [item setRepresentedObject: @{ @"left": left, @"path": path }];
  return item;
}

/* Control Panels and the Chooser, which the Mac has in its Apple menu, go in
   Blue's own menu, a group of their own above the items for the menu bar and
   quitting. */
- (void) addSystemItemsTo: (NSMenu *)blue
{
  NSInteger at = [blue indexOfItemWithTitle: @"Show Blue Menu Bar"];
  NSInteger first = at;

  for (NSDictionary *d in menus)
    {
      if (![[d objectForKey: @"title"] isEqualToString: @"\x14"])
        {
          continue;
        }

      unsigned n = 0;

      for (NSDictionary *i in [d objectForKey: @"items"])
        {
          NSString *title = [i objectForKey: @"title"];

          n++;
          if ([title hasPrefix: @"Control Panels"] || [title hasPrefix: @"Chooser"])
            {
              /* Choosing the folder opens it, submenu or not. */
              NSMenuItem *item = [self addItem: i number: n of: d
                                          left: [d objectForKey: @"left"]
                                            to: blue title: title];

              [item setEnabled: YES];
              [blue removeItem: item];
              [blue insertItem: item atIndex: at++];
            }
        }
    }
  if (at > first)
    {
      [blue insertItem: (id<NSMenuItem>)[NSMenuItem separatorItem] atIndex: at];
    }
}

/*
 * The front application's own menu, as the other menu bar's Apple menu and
 * File menu have it: what the application put above the Apple menu's first
 * line (its About item), and Quit.  "quit" gets where Quit was found.
 */
- (NSMenu *) applicationMenu: (NSString *)name quit: (NSDictionary **)quit
{
  NSMenu *menu = [[NSMenu alloc] initWithTitle: name];
  NSDictionary *apple = nil, *applications = nil, *file = nil, *item = nil;
  unsigned number = 0;

  [menu setAutoenablesItems: NO];
  for (NSDictionary *d in menus)
    {
      if ([[d objectForKey: @"title"] isEqualToString: @"\x14"])
        {
          apple = d;
        }
      if ([[d objectForKey: @"id"] intValue] == -16489)
        {
          applications = d;
        }
    }

  NSArray *items = [apple objectForKey: @"items"];
  unsigned own = 0;

  while (own < [items count]
         && ![[[items objectAtIndex: own] objectForKey: @"title"] hasPrefix: @"-"])
    {
      own++;
    }
  /* With no line, these may be anything: take none. */
  if (own < [items count])
    {
      for (unsigned n = 1; n <= own; n++)
        {
          NSDictionary *i = [items objectAtIndex: n - 1];

          [self addItem: i number: n of: apple left: [apple objectForKey: @"left"]
                     to: menu title: [i objectForKey: @"title"]];
        }
    }

  /* Hide, Hide Others and Show All, which the Mac has in its Application menu,
     before the list of applications. */
  Line(menu);
  unsigned place = 0;

  for (NSDictionary *i in [applications objectForKey: @"items"])
    {
      place++;
      if ([[i objectForKey: @"title"] hasPrefix: @"-"])
        {
          break;
        }
      [self addItem: i number: place of: applications
               left: [applications objectForKey: @"left"]
                 to: menu title: [i objectForKey: @"title"]];
    }

  /* Quit is the Command-Q item, whatever the application calls it. */
  for (NSDictionary *d in menus)
    {
      unsigned n = 0;

      for (NSDictionary *i in [d objectForKey: @"items"])
        {
          n++;
          if (item == nil && [[d objectForKey: @"id"] intValue] > 0
              && [[i objectForKey: @"key"] isEqualToString: @"q"]
              && [i objectForKey: @"submenu"] == nil)
            {
              file = d;
              item = i;
              number = n;
            }
        }
    }
  if (item)
    {
      Line(menu);
      [self addItem: item number: number of: file left: [file objectForKey: @"left"]
                 to: menu title: [@"Quit " stringByAppendingString: name]];
      *quit = @{ @"menu": [file objectForKey: @"id"], @"item": @(number) };
    }
  return menu;
}

/* Takes out item "number" (from 1) and any line this leaves at either end or
   next to another. */
- (void) removeItem: (int)number from: (NSMenu *)menu
{
  int at = number - 1;

  [menu removeItemAtIndex: at];
  if (at < [menu numberOfItems]
      && [(NSMenuItem *)[menu itemAtIndex: at] isSeparatorItem]
      && (at == 0 || [(NSMenuItem *)[menu itemAtIndex: at - 1] isSeparatorItem]))
    {
      [menu removeItemAtIndex: at];
    }
  while ([menu numberOfItems] > 0
         && [(NSMenuItem *)[menu itemAtIndex: [menu numberOfItems] - 1] isSeparatorItem])
    {
      [menu removeItemAtIndex: [menu numberOfItems] - 1];
    }
}

- (void) nativeTick: (NSTimer *)tick
{
  if (BlueWindowsCount() > 0)
    {
      [window orderOut: nil];
    }
  else if (![window isVisible])
    {
      /* Do not take the keyboard from another application. */
      if ([NSApp isActive] && [NSApp keyWindow] == nil)
        {
          [window makeKeyAndOrderFront: nil];
        }
      else
        {
          [window orderFront: nil];
        }
      Vanish(window);
    }

  BlueGuestRefreshMenus();

  NSArray *now = BlueGuestReadMenus();
  /* Disks come and go rarely: look once a second. */
  NSArray *disks = ticks++ % 10 == 0 ? BlueLibraryVolumeNames() : volumes;

  NSString *others = ticks % 10 == 1 ? BlueInstancesState() : running;

  if ([now count] == 0 || ([now isEqual: menus] && [disks isEqual: volumes]
                           && [others isEqual: running]))
    {
      return;
    }
  /* Another application: its menus are as it last left them. */
  NSString *name = BlueGuestAppName(now);
  if (name && ![name isEqualToString: front])
    {
      BlueGuestMenusStale();
    }
  menus = now;
  front = name;
  volumes = disks;
  running = others;

  NSMenu *main = [self mainMenu];
  NSDictionary *quit = nil;

  [self addSystemItemsTo: (NSMenu *)[[main itemAtIndex: 0] submenu]];
  if (name)
    {
      NSMenu *app = [self applicationMenu: name quit: &quit];

      if ([app numberOfItems] > 0)
        {
          [main setSubmenu: app
                   forItem: [main addItemWithTitle: name action: NULL
                                     keyEquivalent: @""]];
        }
    }

  for (unsigned m = 0; m < [menus count]; m++)
    {
      NSDictionary *d = [menus objectAtIndex: m];
      NSString *title = [d objectForKey: @"title"];

      /* The Application menu (negative id) has its place above. */
      if ([[d objectForKey: @"id"] intValue] < 0 && [[d objectForKey: @"id"] intValue] != -16490)
        {
          continue;
        }
      /* Nor has the Apple menu: Gershwin's own system menu is in its place. */
      if ([title isEqualToString: @"\x14"])
        {
          continue;
        }
      NSMenu *converted = [self menu: d title: title
                                left: [d objectForKey: @"left"] path: @[]];

      if ([[quit objectForKey: @"menu"] isEqual: [d objectForKey: @"id"]])
        {
          [self removeItem: [[quit objectForKey: @"item"] intValue] from: converted];
        }
      /* It may have held nothing but Quit. */
      if ([converted numberOfItems] == 0)
        {
          continue;
        }
      [main setSubmenu: converted
               forItem: [main addItemWithTitle: title action: NULL
                                 keyEquivalent: @""]];
    }
  [NSApp setMainMenu: main];
}

@end
