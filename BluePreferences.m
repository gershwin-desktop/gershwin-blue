/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BluePreferences.h"

#import "BlueBackends.h"
#import "BlueStorage.h"
#import "BlueWindows.h"

NSString * const BlueMenuBarMacOS = @"overlay";
NSString * const BlueMenuBarGershwin = @"native";

@implementation BluePreferences
{
  NSWindow *window;
  NSPopUpButton *choice;
  NSPopUpButton *which;
  NSPopUpButton *system;
  BlueStorage *storage;
}

- (void) label: (NSString *)text at: (CGFloat)y
{
  NSTextField *label = [[NSTextField alloc]
                         initWithFrame: NSMakeRect(20, y, 90, 22)];

  [label setStringValue: text];
  [label setBezeled: NO];
  [label setDrawsBackground: NO];
  [label setEditable: NO];
  [label setSelectable: NO];
  [[window contentView] addSubview: label];
}

- (void) build
{
  NSArray *systems = BlueBackendSystems([_delegate backend]);
  BOOL several = [BlueBackendNames() count] > 1;
  /* A guest shown whole has no windows to frame. */
  BOOL frames = ![_delegate wholeScreen];
  CGFloat height = 132 + (several ? 32 : 0) + ([systems count] > 1 ? 32 : 0)
    + (frames ? 28 : 0);

  window = [[NSWindow alloc] initWithContentRect: NSMakeRect(0, 0, 340, height)
                                       styleMask: NSTitledWindowMask
                                                  | NSClosableWindowMask
                                         backing: NSBackingStoreBuffered
                                           defer: NO];
  [window setTitle: @"Preferences"];
  [window setReleasedWhenClosed: NO];
  /* Guest windows stay below it: BlueWindows looks for the level. */
  [window setLevel: NSFloatingWindowLevel];

  [self label: @"Menu bar:" at: 90];

  choice = [[NSPopUpButton alloc] initWithFrame: NSMakeRect(115, 90, 205, 22)
                                      pullsDown: NO];
  [choice addItemWithTitle: @"Blue Environment"];
  [choice addItemWithTitle: @"Gershwin"];
  [choice setTarget: self];
  [choice setAction: @selector(chosen:)];
  /* A guest shown whole keeps its own menus. */
  [choice setEnabled: ![_delegate wholeScreen]];
  [[window contentView] addSubview: choice];

  if ([systems count] > 1)
    {
      CGFloat y = several ? 156 : 124;

      [self label: @"System:" at: y];
      system = [[NSPopUpButton alloc]
                 initWithFrame: NSMakeRect(115, y, 205, 22) pullsDown: NO];
      [system addItemsWithTitles: systems];
      [system selectItemWithTitle: BlueBackendSystem([_delegate backend])];
      [system setToolTip: @"Used from the next start of Blue."];
      [system setTarget: self];
      [system setAction: @selector(system:)];
      [[window contentView] addSubview: system];
    }

  if (frames)
    {
      NSButton *native = [[NSButton alloc]
        initWithFrame: NSMakeRect(115, height - 34, 205, 24)];

      [native setButtonType: NSSwitchButton];
      [native setTitle: @"Gershwin window frames"];
      [native setState: [[NSUserDefaults standardUserDefaults]
                          boolForKey: BlueNativeFramesDefault]
                          ? NSOnState : NSOffState];
      [native setTarget: self];
      [native setAction: @selector(frames:)];
      [[window contentView] addSubview: native];
    }

  /* Only when there is a choice of backends to build into Blue. */
  if (several)
    {
      [self label: @"Backend:" at: 124];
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

  NSButton *library = [[NSButton alloc]
                        initWithFrame: NSMakeRect(220, 52, 100, 24)];
  [library setTitle: @"Library..."];
  [library setTarget: self];
  [library setAction: @selector(library:)];
  if (![_delegate waiting] && [_delegate hasDrives])
    {
      [[window contentView] addSubview: library];
    }

  NSButton *downloads = [[NSButton alloc]
                          initWithFrame: NSMakeRect(115, 52, 100, 24)];
  [downloads setTitle: @"Downloads..."];
  [downloads setTarget: self];
  [downloads setAction: @selector(storage:)];
  [[window contentView] addSubview: downloads];

  /* A suspended Mac takes no processor time. */
  NSButton *suspend = [[NSButton alloc] initWithFrame: NSMakeRect(20, 52, 90, 24)];
  [suspend setButtonType: NSSwitchButton];
  [suspend setTitle: @"Suspend"];
  [suspend setTarget: self];
  [suspend setAction: @selector(suspend:)];
  if (![_delegate waiting])
    {
      [[window contentView] addSubview: suspend];
    }

  /* With the Mac OS menu bar on screen there is no Gershwin menu to quit. */
  NSButton *quit = [[NSButton alloc] initWithFrame: NSMakeRect(220, 16, 100, 24)];
  [quit setTitle: @"Quit Blue"];
  [quit setTarget: NSApp];
  [quit setAction: @selector(terminate:)];
  [[window contentView] addSubview: quit];
  NSButton *screen = [[NSButton alloc]
                       initWithFrame: NSMakeRect(20, 16, 180, 24)];
  [screen setTitle: [_delegate waiting] ? @"Start Blue Environment"
                                        : @"Show Blue Environment"];
  [screen setTarget: self];
  [screen setAction: [_delegate waiting] ? @selector(start:)
                                         : @selector(screen:)];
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
  BlueStandApart(window);
  [window makeKeyAndOrderFront: nil];
}

- (void) close
{
  [window close];
  window = nil;
}

- (void) start: (id)sender
{
  [_delegate start];
}

- (void) showingMenuBar: (NSString *)kind
{
  [choice selectItemAtIndex: [kind isEqualToString: BlueMenuBarGershwin] ? 1 : 0];
}

- (void) backend: (id)sender
{
  [[NSUserDefaults standardUserDefaults] setObject: [sender titleOfSelectedItem]
                                            forKey: BlueBackendDefault];
  /* The systems listed are those of the backend that is loaded. */
  [system setEnabled: [[sender titleOfSelectedItem]
                        isEqualToString: [[_delegate backend] name]]];
}

- (void) system: (id)sender
{
  [[NSUserDefaults standardUserDefaults]
    setObject: [sender titleOfSelectedItem]
       forKey: BlueSystemDefault([_delegate backend])];
}

- (void) frames: (id)sender
{
  [[NSUserDefaults standardUserDefaults]
    setBool: [sender state] == NSOnState
     forKey: BlueNativeFramesDefault];
}

- (void) suspend: (id)sender
{
  blueEmu->SetPaused([sender state] == NSOnState);
}

- (void) library: (id)sender
{
  [_delegate showLibrary: sender];
}

- (void) storage: (id)sender
{
  if (storage == nil)
    {
      storage = [[BlueStorage alloc]
                  initWithBackend: [[_delegate backend] name]];
    }
  [storage show];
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
