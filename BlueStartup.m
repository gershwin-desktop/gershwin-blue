/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueStartup.h"
#import "BlueScreenView.h"

/* The window's margin, and the height of each thing in it. */
enum { Width = 440, Margin = 20, LabelHeight = 18, BarHeight = 16,
       RowHeight = 24, Gap = 12,
       Height = Margin + LabelHeight + Gap / 2 + BarHeight + Gap + RowHeight
         + Margin,
       DetailHeight = 108,
       AskHeight = Margin + LabelHeight + Gap + DetailHeight + Gap + RowHeight
         + Margin };

@interface BlueStartup () <NSWindowDelegate>
@end

@implementation BlueStartup
{
  NSWindow *window;
  NSTextField *label;
  NSProgressIndicator *bar;
  NSButton *disclosure;
  NSTextField *caption;
  NSButton *cancel;
  BlueScreenView *screen;
  NSTextField *detail;
  NSButton *go;
  void (^next)(void);
}

static NSTextField *Text(NSString *string)
{
  NSTextField *field = [[NSTextField alloc] initWithFrame: NSZeroRect];

  [field setStringValue: string];
  [field setBezeled: NO];
  [field setDrawsBackground: NO];
  [field setEditable: NO];
  [field setSelectable: NO];
  return field;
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
  [window setDelegate: self];
  NSView *content = [window contentView];

  label = Text(@"");
  [content addSubview: label];

  bar = [[NSProgressIndicator alloc] initWithFrame: NSZeroRect];
  [bar setIndeterminate: NO];
  [bar setMaxValue: 1.0];
  [content addSubview: bar];

  disclosure = [[NSButton alloc] initWithFrame: NSZeroRect];
  [disclosure setButtonType: NSOnOffButton];
  [disclosure setBezelStyle: NSDisclosureBezelStyle];
  [disclosure setTitle: @""];
  [disclosure setTarget: self];
  [disclosure setAction: @selector(toggleScreen:)];
  [content addSubview: disclosure];

  caption = Text(NSLocalizedString(@"Show startup screen", @""));
  [content addSubview: caption];

  detail = Text(@"");
  [[detail cell] setWraps: YES];
  [detail setHidden: YES];
  [content addSubview: detail];

  go = [[NSButton alloc] initWithFrame: NSZeroRect];
  [go setTarget: self];
  [go setAction: @selector(go:)];
  [go setKeyEquivalent: @"\r"];
  [go setHidden: YES];
  [content addSubview: go];

  cancel = [[NSButton alloc] initWithFrame: NSZeroRect];
  [cancel setTitle: NSLocalizedString(@"Stop", @"")];
  [cancel setTarget: target];
  [cancel setAction: stop];
  [content addSubview: cancel];
  [self layout];
  [window center];
  return self;
}

/* From the top down, so that nothing overlaps whatever height the window
   manager gives the window; the screen takes what is left. */
- (void) layout
{
  NSSize size = [[window contentView] bounds].size;
  CGFloat wide = size.width - 2 * Margin;
  CGFloat y = size.height - Margin - LabelHeight;

  [label setFrame: NSMakeRect(Margin - 2, y, wide + 4, LabelHeight)];
  if (next != nil)
    {
      [detail setFrame: NSMakeRect(Margin - 2, Margin + RowHeight + Gap,
                                   wide + 4, y - Gap - Margin - RowHeight - Gap)];
      [go setFrame: NSMakeRect(size.width - Margin - 100, Margin, 100,
                               RowHeight)];
      [cancel setFrame: NSMakeRect(size.width - Margin - 100 - Gap - 90, Margin,
                                   90, RowHeight)];
      [[window contentView] setNeedsDisplay: YES];
      return;
    }
  y -= Gap / 2 + BarHeight;
  [bar setFrame: NSMakeRect(Margin, y, wide, BarHeight)];
  y -= Gap + RowHeight;
  [disclosure setFrame: NSMakeRect(Margin, y + 4, 16, 16)];
  [caption setFrame: NSMakeRect(Margin + 20, y + 3, 200, LabelHeight)];
  [cancel setFrame: NSMakeRect(size.width - Margin - 90, y, 90, RowHeight)];
  if (screen != nil)
    {
      NSSize host = [[NSScreen mainScreen] frame].size;
      CGFloat high = MAX(MIN(wide * host.height / host.width,
                             y - Gap - Margin), 0);
      CGFloat across = high * host.width / host.height;

      [screen setFrame: NSMakeRect((size.width - across) / 2, y - Gap - high,
                                   across, high)];
    }
  [[window contentView] setNeedsDisplay: YES];
}

- (void) windowDidResize: (NSNotification *)note
{
  [self layout];
}

/* The disclosure triangle shows the environment starting up, below. */
- (void) toggleScreen: (id)sender
{
  NSSize host = [[NSScreen mainScreen] frame].size;
  CGFloat high = (Width - 2 * Margin) * host.height / host.width;
  BOOL show = screen == nil;
  NSRect frame = [window frame];
  NSSize inside = [[window contentView] bounds].size;
  /* With a UI scale factor, the frame is in pixels, the views are not. */
  CGFloat scale = NSWidth(frame) / inside.width;
  CGFloat grow = ((show ? Height + Gap + high : Height) - inside.height)
    * scale;

  if (show)
    {
      screen = [[BlueScreenView alloc] initWithFrame: NSZeroRect];
      [[window contentView] addSubview: screen];
      [screen start];
    }
  else
    {
      [screen stop];
      [screen removeFromSuperview];
      screen = nil;
    }
  /* The title bar stays where it is, unless the window would then reach
     below the screen or behind the Dock. */
  frame.size.height += grow;
  frame.origin.y = MAX(frame.origin.y - grow,
                       NSMinY([[window screen] visibleFrame]));
  [window setFrame: frame display: YES];
  [self layout];
}

/* Switches between progress and a question. */
- (void) asking: (BOOL)asking
{
  [detail setHidden: !asking];
  [go setHidden: !asking];
  [bar setHidden: asking];
  [disclosure setHidden: asking];
  [caption setHidden: asking];
  [cancel setTitle: asking ? NSLocalizedString(@"Quit", @"")
                           : NSLocalizedString(@"Stop", @"")];
  NSSize inside = [[window contentView] bounds].size;
  NSRect frame = [window frame];
  CGFloat grow = ((asking ? AskHeight : Height) - inside.height)
    * (NSWidth(frame) / inside.width);

  if (screen == nil && grow != 0)
    {
      frame.size.height += grow;
      frame.origin.y -= grow;
      [window setFrame: frame display: YES];
    }
  [self layout];
}

- (void) ask: (NSString *)title detail: (NSString *)text
      button: (NSString *)button then: (void (^)(void))then
{
  next = [then copy];
  [label setStringValue: title];
  [label setFont: [NSFont boldSystemFontOfSize: 0]];
  [detail setStringValue: text];
  [go setTitle: button];
  [self asking: YES];
  [NSApp activateIgnoringOtherApps: YES];
  [window makeKeyAndOrderFront: nil];
}

- (void) go: (id)sender
{
  void (^then)(void) = next;

  next = nil;
  [label setFont: [NSFont systemFontOfSize: 0]];
  [self asking: NO];
  then();
}

- (void) setUnknown: (BOOL)unknown
{
  if ([bar isIndeterminate] == unknown)
    {
      return;
    }
  if (!unknown)
    {
      [bar stopAnimation: nil];
    }
  [bar setIndeterminate: unknown];
  if (unknown)
    {
      [bar startAnimation: nil];
    }
}

- (void) show: (NSString *)status fraction: (double)fraction
{
  [label setStringValue: status];
  [self setUnknown: fraction < 0];
  if (fraction >= 0)
    {
      [bar setDoubleValue: fraction];
    }
  if (![window isVisible])
    {
      [NSApp activateIgnoringOtherApps: YES];
      [window makeKeyAndOrderFront: nil];
    }
}

- (void) close
{
  [bar stopAnimation: nil];
  [screen stop];
  [window close];
}
@end
