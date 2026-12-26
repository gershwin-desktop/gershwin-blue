/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import "BlueStartup.h"
#import "BlueScreenView.h"

enum { Width = 440, Height = 90 };

@implementation BlueStartup
{
  NSWindow *window;
  NSTextField *label;
  NSProgressIndicator *bar;
  BlueScreenView *screen;
}

- (instancetype) initWithTarget: (id)target stop: (SEL)stop
{
  if ((self = [super init]) == nil)
    {
      return nil;
    }
  window = [[NSWindow alloc] initWithContentRect: NSMakeRect(0, 0, Width, Height)
                                       styleMask: NSTitledWindowMask
                                         backing: NSBackingStoreBuffered
                                           defer: NO];
  [window setTitle: @"Blue"];
  [window setReleasedWhenClosed: NO];
  NSView *content = [window contentView];

  label = [[NSTextField alloc] initWithFrame: NSMakeRect(20, 60, 400, 20)];
  [label setBezeled: NO];
  [label setDrawsBackground: NO];
  [label setEditable: NO];
  [label setSelectable: NO];
  [label setAutoresizingMask: NSViewMinYMargin];
  [content addSubview: label];

  bar = [[NSProgressIndicator alloc] initWithFrame: NSMakeRect(20, 40, 400, 16)];
  [bar setIndeterminate: NO];
  [bar setMaxValue: 1.0];
  [bar setAutoresizingMask: NSViewMinYMargin];
  [content addSubview: bar];

  NSButton *reveal = [[NSButton alloc] initWithFrame: NSMakeRect(20, 8, 180, 24)];
  [reveal setTitle: @"Show Blue Environment"];
  [reveal setTarget: self];
  [reveal setAction: @selector(reveal:)];
  [reveal setAutoresizingMask: NSViewMinYMargin];
  [content addSubview: reveal];

  NSButton *cancel = [[NSButton alloc] initWithFrame: NSMakeRect(320, 8, 100, 24)];
  [cancel setTitle: @"Stop"];
  [cancel setTarget: target];
  [cancel setAction: stop];
  [cancel setAutoresizingMask: NSViewMinYMargin];
  [content addSubview: cancel];
  [window center];
  return self;
}

/* Like Classic's disclosure triangle: the Mac starting up, below. */
- (void) reveal: (id)sender
{
  if (screen != nil)
    {
      return;
    }
  NSSize host = [[NSScreen mainScreen] frame].size;
  CGFloat height = 400 * host.height / host.width;
  NSRect frame = [window frame];

  frame.size.height += height + 10;
  frame.origin.y -= height + 10;
  [window setFrame: frame display: YES];
  screen = [[BlueScreenView alloc] initWithFrame:
             NSMakeRect(20, 10, 400, height)];
  [[window contentView] addSubview: screen];
  [screen start];
}

- (void) show: (NSString *)status fraction: (double)fraction
{
  [label setStringValue: status];
  [bar setDoubleValue: fraction];
  if (![window isVisible])
    {
      [NSApp activateIgnoringOtherApps: YES];
      [window makeKeyAndOrderFront: nil];
    }
}

- (void) close
{
  [screen stop];
  [window close];
}
@end
