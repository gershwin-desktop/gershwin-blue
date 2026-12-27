/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BluePreferences.h"
#import "BlueLog.h"

#import "BlueBackends.h"
#import "BlueDownload.h"
#import "BlueGuest.h"
#import "BlueIdle.h"
#import "BlueRecovery.h"
#import "BlueStorage.h"
#import "BlueViews.h"
#import "BlueWindows.h"

NSString * const BlueMenuBarMacOS = @"overlay";
NSString * const BlueMenuBarGershwin = @"native";
static NSString * const BlueBootChimeDefault = @"BlueSuppressBootChime";

BOOL BlueSuppressesBootChime(void)
{
  id set = [[NSUserDefaults standardUserDefaults]
             objectForKey: BlueBootChimeDefault];

  return set == nil || [set boolValue];
}

@implementation BluePopUp
/* A list that a click left open does not go away with its window by itself. */
- (void) viewDidMoveToWindow
{
  [super viewDidMoveToWindow];
  [[NSNotificationCenter defaultCenter] removeObserver: self
    name: NSWindowWillCloseNotification object: nil];
  if ([self window] != nil)
    {
      [[NSNotificationCenter defaultCenter] addObserver: self
        selector: @selector(dismiss:) name: NSWindowWillCloseNotification
        object: [self window]];
    }
}

- (void) dismiss: (NSNotification *)note
{
  [[self cell] dismissPopUp];
}

- (void) dealloc
{
  [[NSNotificationCenter defaultCenter] removeObserver: self];
}

- (void) mouseDown: (NSEvent *)event
{
  NSInteger level = [[self window] level];

  [[self window] setLevel: NSNormalWindowLevel];
  [super mouseDown: event];
  [[self window] setLevel: level];
}
@end

@implementation BluePreferences
{
  NSWindow *window;
  NSPopUpButton *choice;
  NSPopUpButton *system;
  NSPopUpButton *runs;
  NSPopUpButton *views;
  NSButton *whole;
  NSArray *systems;
  BlueStorage *storage;
}

enum { Width = 420, Margin = 20, LabelWidth = 110, Field = 135,
       FieldWidth = Width - Field - Margin };

- (NSTextField *) text: (NSString *)text frame: (NSRect)frame
{
  NSTextField *label = [[NSTextField alloc] initWithFrame: frame];

  [label setStringValue: text];
  [label setBezeled: NO];
  [label setDrawsBackground: NO];
  [label setEditable: NO];
  [label setSelectable: NO];
  [[window contentView] addSubview: label];
  return label;
}

- (void) label: (NSString *)text at: (CGFloat)y
{
  [self text: text frame: NSMakeRect(Margin, y, LabelWidth, 22)];
}

- (NSButton *) button: (NSString *)title action: (SEL)action
                frame: (NSRect)frame
{
  NSButton *button = [[NSButton alloc] initWithFrame: frame];

  [button setTitle: title];
  [button setTarget: self];
  [button setAction: action];
  [[window contentView] addSubview: button];
  return button;
}

- (NSButton *) checkbox: (NSString *)title action: (SEL)action
                     on: (BOOL)on at: (CGFloat)y
{
  NSButton *box = [self button: title action: action
                         frame: NSMakeRect(Field, y, FieldWidth, 24)];

  [box setButtonType: NSSwitchButton];
  [box setState: on ? NSOnState : NSOffState];
  return box;
}

- (BlueDownload *) files
{
  return [[BlueDownload alloc] initWithFolder: [_delegate folder]
    items: [[_delegate backend] downloads]];
}

/* Those that can start the system of this title. */
- (NSArray *) waysToStart: (NSString *)title
{
  NSMutableArray *ways = [NSMutableArray array];

  for (NSDictionary *s in systems)
    {
      if ([[s objectForKey: @"title"] isEqualToString: title])
        {
          [ways addObject: s];
        }
    }
  return ways;
}

/* Lists what the chosen system runs on; "way" is the one selected. */
- (void) showWaysOf: (NSDictionary *)way
{
  NSArray *ways = [self waysToStart: [way objectForKey: @"title"]];

  [runs removeAllItems];
  for (NSDictionary *s in ways)
    {
      [runs addItemWithTitle: [s objectForKey: @"runsOn"]];
    }
  [runs selectItemWithTitle: [way objectForKey: @"runsOn"]];
  [runs setEnabled: [ways count] > 1];
}

/* The one that is running, or about to. */
- (void) selectSystem
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSString *backend = [defaults stringForKey: BlueBackendDefault]
    ?: [[_delegate backend] name];
  NSString *chosen = [backend isEqualToString: [[_delegate backend] name]]
    ? BlueBackendSystem([_delegate backend])
    : [defaults stringForKey: [@"BlueSystem-" stringByAppendingString:
                                               backend]];

  for (NSDictionary *s in systems)
    {
      if ([[s objectForKey: @"backend"] isEqualToString: backend]
          && ([s objectForKey: @"system"] == nil
              || chosen == nil
              || [[s objectForKey: @"system"] isEqualToString: chosen]))
        {
          [system selectItemWithTitle: [s objectForKey: @"title"]];
          [self showWaysOf: s];
          return;
        }
    }
}

- (void) build
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  /* A guest shown whole has no windows to frame. */
  BOOL frames = ![_delegate wholeScreen];
  BOOL several;
  CGFloat y, height;

  systems = BlueStartupSystems();
  several = [systems count] > 1;
  height = 322 + (several ? 88 : 0) + (frames ? 26 : 0);
  window = [[NSWindow alloc]
    initWithContentRect: NSMakeRect(0, 0, Width, height)
              styleMask: NSTitledWindowMask | NSClosableWindowMask
                backing: NSBackingStoreBuffered
                  defer: NO];
  [window setTitle: NSLocalizedString(@"Preferences", @"")];
  [window setReleasedWhenClosed: NO];
  /* Guest windows stay below it: BlueWindows looks for the level. */
  [window setLevel: NSFloatingWindowLevel];

  y = height - 40;
  if (several)
    {
      [self label: NSLocalizedString(@"Startup system:", @"") at: y];
      system = [[BluePopUp alloc]
        initWithFrame: NSMakeRect(Field, y, FieldWidth, 22) pullsDown: NO];
      for (NSDictionary *s in systems)
        {
          if ([system indexOfItemWithTitle: [s objectForKey: @"title"]] < 0)
            {
              [system addItemWithTitle: [s objectForKey: @"title"]];
            }
        }
      [system setTarget: self];
      [system setAction: @selector(system:)];
      [[window contentView] addSubview: system];
      y -= 32;
      [self label: NSLocalizedString(@"Runs on:", @"") at: y];
      runs = [[BluePopUp alloc]
        initWithFrame: NSMakeRect(Field, y, FieldWidth, 22) pullsDown: NO];
      [runs setTarget: self];
      [runs setAction: @selector(runs:)];
      [[window contentView] addSubview: runs];
      [self selectSystem];
      NSTextField *note = [self text:
        NSLocalizedString(@"Used the next time Blue starts.", @"")
        frame: NSMakeRect(Field - 2, y - 24, FieldWidth, 18)];

      [note setFont: [NSFont systemFontOfSize:
                       [NSFont smallSystemFontSize]]];
      y -= 56;
    }

  [self label: NSLocalizedString(@"Menu bar:", @"") at: y];
  choice = [[BluePopUp alloc]
    initWithFrame: NSMakeRect(Field, y, FieldWidth, 22) pullsDown: NO];
  [choice addItemWithTitle: NSLocalizedString(@"Blue Environment", @"")];
  [choice addItemWithTitle: @"Gershwin"];
  [choice setTarget: self];
  [choice setAction: @selector(chosen:)];
  /* A guest shown whole keeps its own menus. */
  [choice setEnabled: ![_delegate wholeScreen]];
  [[window contentView] addSubview: choice];

  y -= 32;
  if (frames)
    {
      [self checkbox: NSLocalizedString(@"Gershwin window frames", @"")
              action: @selector(frames:)
                  on: [defaults boolForKey: BlueNativeFramesDefault] at: y];
      y -= 26;
    }
  [self checkbox: NSLocalizedString(@"Window and Full Screen views", @"")
          action: @selector(viewModes:)
              on: [defaults boolForKey: BlueViewModesDefault] at: y];
  y -= 32;
  [self label: NSLocalizedString(@"View:", @"") at: y];
  views = [[BluePopUp alloc]
    initWithFrame: NSMakeRect(Field, y, FieldWidth, 22) pullsDown: NO];
  for (NSString *view in [self viewNames])
    {
      [views addItemWithTitle: view];
    }
  [views setTarget: self];
  [views setAction: @selector(view:)];
  [[window contentView] addSubview: views];
  [self showingView: [_delegate view]];
  y -= 26;
  [defaults registerDefaults: @{ BluePauseDefault: @YES,
                                 BlueUseScaleDefault: @YES,
                                 BlueWholeScaleDefault: @YES }];
  [self checkbox: NSLocalizedString(@"Pause when not in use", @"")
          action: @selector(pause:)
              on: [defaults boolForKey: BluePauseDefault] at: y];

  y -= 26;
  [self checkbox: NSLocalizedString(@"Suppress boot chime", @"")
          action: @selector(bootChime:)
              on: BlueSuppressesBootChime() at: y];

  y -= 26;
  [self checkbox: NSLocalizedString(@"Use Scale Factor", @"")
          action: @selector(useScale:)
              on: [defaults boolForKey: BlueUseScaleDefault] at: y];
  y -= 26;
  whole = [self checkbox: NSLocalizedString(@"Scale to whole multiples", @"")
                  action: @selector(wholeScale:)
                      on: [defaults boolForKey: BlueWholeScaleDefault] at: y];
  [whole setFrame: NSMakeRect(Field + 18, y, FieldWidth - 18, 24)];
  [whole setEnabled: [defaults boolForKey: BlueUseScaleDefault]];
  NSTextField *later = [self text:
    NSLocalizedString(@"Used the next time Blue starts.", @"")
    frame: NSMakeRect(Field - 2, y - 20, FieldWidth, 18)];

  [later setFont: [NSFont systemFontOfSize: [NSFont smallSystemFontSize]]];

  CGFloat third = (Width - 2 * Margin - 2 * 8) / 3;
  if (![_delegate waiting] && [_delegate hasDrives])
    {
      [self button: NSLocalizedString(@"Disks and CDs...", @"")
            action: @selector(library:)
             frame: NSMakeRect(Margin, 52, third, 24)];
    }
  [self button: NSLocalizedString(@"Downloads...", @"")
        action: @selector(storage:)
         frame: NSMakeRect(Margin + third + 8, 52, third, 24)];
  if ([[self files] hasDisks])
    {
      [self button: NSLocalizedString(@"Reset Disk...", @"")
            action: @selector(reset:)
             frame: NSMakeRect(Margin + 2 * (third + 8), 52, third, 24)];
    }

  /* With the guest's menu bar on screen there is no Gershwin menu to quit. */
  NSButton *quit = [self button: NSLocalizedString(@"Quit Blue", @"")
                         action: @selector(terminate:)
                          frame: NSMakeRect(Width - Margin - 100, 16, 100, 24)];
  [quit setTarget: NSApp];
  [self button: [_delegate waiting]
                  ? NSLocalizedString(@"Start Blue Environment", @"")
                  : NSLocalizedString(@"Show Blue Environment", @"")
        action: [_delegate waiting] ? @selector(start:) : @selector(screen:)
         frame: NSMakeRect(Margin, 16, 200, 24)];
  [self button: NSLocalizedString(@"Show Log", @"") action: @selector(log:)
         frame: NSMakeRect(Margin + 208, 16, 80, 24)];
  [window center];
}

- (void) log: (id)sender
{
  BlueLogShow();
}

- (void) show: (NSString *)kind
{
  if (window == nil)
    {
      [self build];
    }
  [self showingMenuBar: kind];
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

- (void) system: (id)sender
{
  NSDictionary *way = [[self waysToStart: [system titleOfSelectedItem]]
                        firstObject];

  [self showWaysOf: way];
  BlueChooseStartupSystem(way);
}

- (void) runs: (id)sender
{
  BlueChooseStartupSystem([[self waysToStart: [system titleOfSelectedItem]]
                            objectAtIndex: [runs indexOfSelectedItem]]);
}

/* In the order of the pop-up, with what the defaults store. */
- (NSArray *) viewKinds
{
  return [_delegate wholeScreen]
    ? @[ BlueViewWindow, BlueViewFullScreen ]
    : @[ BlueViewSeparate, BlueViewWindow, BlueViewFullScreen ];
}

- (NSArray *) viewNames
{
  NSDictionary *names = @{
    BlueViewSeparate: NSLocalizedString(@"Separate Windows", @""),
    BlueViewWindow: NSLocalizedString(@"In a Window", @""),
    BlueViewFullScreen: NSLocalizedString(@"Full Screen", @"") };
  NSMutableArray *shown = [NSMutableArray array];

  for (NSString *kind in [self viewKinds])
    {
      [shown addObject: [names objectForKey: kind]];
    }
  return shown;
}

- (void) showingView: (NSString *)view
{
  NSUInteger at = [[self viewKinds] indexOfObject: view ?: BlueViewSeparate];

  [views selectItemAtIndex: at == NSNotFound ? 0 : at];
  [views setEnabled: [[NSUserDefaults standardUserDefaults]
                       boolForKey: BlueViewModesDefault]
                       && ![_delegate waiting]];
}

- (void) viewModes: (id)sender
{
  [[NSUserDefaults standardUserDefaults]
    setBool: [sender state] == NSOnState
     forKey: BlueViewModesDefault];
  [_delegate viewModesChanged];
}

- (void) view: (id)sender
{
  [_delegate useView: [[self viewKinds]
                        objectAtIndex: [views indexOfSelectedItem]]];
}

- (void) frames: (id)sender
{
  [[NSUserDefaults standardUserDefaults]
    setBool: [sender state] == NSOnState
     forKey: BlueNativeFramesDefault];
}

- (void) pause: (id)sender
{
  [[NSUserDefaults standardUserDefaults]
    setBool: [sender state] == NSOnState
     forKey: BluePauseDefault];
}

- (void) bootChime: (id)sender
{
  [[NSUserDefaults standardUserDefaults]
    setBool: [sender state] == NSOnState
     forKey: BlueBootChimeDefault];
}

- (void) useScale: (id)sender
{
  BOOL on = [sender state] == NSOnState;

  [[NSUserDefaults standardUserDefaults] setBool: on
                                          forKey: BlueUseScaleDefault];
  [whole setEnabled: on];
}

- (void) wholeScale: (id)sender
{
  [[NSUserDefaults standardUserDefaults]
    setBool: [sender state] == NSOnState
     forKey: BlueWholeScaleDefault];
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

- (void) reset: (id)sender
{
  if (BlueRecoveryConfirmReset([self files]))
    {
      [_delegate resetDisk];
    }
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
