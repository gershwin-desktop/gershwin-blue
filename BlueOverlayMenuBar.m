/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import "BlueOverlayMenuBar.h"
#import "BlueGuest.h"
#import "BlueBackends.h"

#include <X11/Xlib.h>

/* The menu in the menu bar and the submenus open from it. */
#define LEVELS 5

static Display *dpy;

static BOOL buttonDown = NO;

/* A borderless view showing one rectangle of the guest screen. */
@interface BlueGuestView : NSView
@property (strong) NSBitmapImageRep *rep;
@end

@implementation BlueGuestView
- (void) drawRect: (NSRect)rect
{
  [_rep drawInRect: [self bounds]];
}

- (BOOL) acceptsFirstMouse: (NSEvent *)event
{
  return YES;
}

/* Mac OS 9 has no use for a second button, so it opens Preferences. */
- (void) rightMouseDown: (NSEvent *)event
{
  [NSApp sendAction: @selector(showPreferences:) to: [NSApp delegate]
               from: self];
}

- (void) mouseDown: (NSEvent *)event
{
  NSPoint p = BlueGuestPointer();
  BlueGuestPress(p.x, p.y);
  buttonDown = YES;
}

- (void) mouseDragged: (NSEvent *)event
{
  NSPoint p = BlueGuestPointer();
  blueEmu->MouseMove(p.x, p.y);
}

- (void) mouseUp: (NSEvent *)event
{
  NSPoint p = BlueGuestPointer();
  blueEmu->MouseMove(p.x, p.y);
  blueEmu->MouseButton(0);
  buttonDown = NO;
}
@end

static NSWindow *GuestWindow(void)
{
  NSWindow *w = [[NSWindow alloc] initWithContentRect: NSMakeRect(0, 0, 10, 10)
                                            styleMask: NSBorderlessWindowMask
                                              backing: NSBackingStoreBuffered
                                                defer: NO];
  [w setContentView: [[BlueGuestView alloc] initWithFrame: NSMakeRect(0, 0, 10, 10)]];
  [w setLevel: NSScreenSaverWindowLevel];
  [w setReleasedWhenClosed: NO];
  /* The window manager keeps windows below Menu; step around it. */
  XSetWindowAttributes a = { .override_redirect = True };
  XChangeWindowAttributes(dpy, (Window)(uintptr_t)[w windowRef],
                          CWOverrideRedirect, &a);
  XSync(dpy, False);
  return w;
}

@implementation BlueOverlayMenuBar
{
  NSWindow *bar, *drops[LEVELS];
  NSTimer *timer;
}

- (void) start
{
  if (dpy == NULL)
    {
      dpy = XOpenDisplay(NULL);
    }
  bar = GuestWindow();
  for (int i = 0; i < LEVELS; i++)
    {
      drops[i] = GuestWindow();
    }
  timer = [NSTimer scheduledTimerWithTimeInterval: 0.1 target: self
    selector: @selector(overlayTick:) userInfo: nil repeats: YES];
}

- (void) stop
{
  [timer invalidate];
  [bar close];
  for (int i = 0; i < LEVELS; i++)
    {
      [drops[i] close];
    }
}

- (void) show: (NSRect)guestRect in: (NSWindow *)window
{
  BlueGuestView *view = [window contentView];
  CGFloat screen = NSHeight([[NSScreen mainScreen] frame]);
  NSRect frame = NSMakeRect(NSMinX(guestRect), screen - NSMaxY(guestRect),
                            NSWidth(guestRect), NSHeight(guestRect));

  [view setRep: BlueGuestCrop(guestRect)];
  if (NSEqualRects([window frame], frame) == NO || [window isVisible] == NO)
    {
      [window setFrame: frame display: NO];
      [window orderFrontRegardless];
    }
  [view setNeedsDisplay: YES];
  XRaiseWindow(dpy, (Window)(uintptr_t)[window windowRef]);
  XFlush(dpy);
}

- (void) overlayTick: (NSTimer *)tick
{
  unsigned barHeight = BlueGuestRead(0x0baa, 2);
  uint32_t save = BlueGuestRead(BlueGuestRead(0x0b5c, 4) & 0x7fffffff, 4) & 0x7fffffff;
  /* The offset of the deepest open menu's 28-byte entry; 0 with none open. */
  unsigned open = save != 0 ? BlueGuestRead(save, 2) : 0;
  int shown = 0;

  if (open || buttonDown)
    {
      NSPoint p = BlueGuestPointer();
      blueEmu->MouseMove(p.x, p.y);
    }
  CGFloat width = NSWidth([[NSScreen mainScreen] frame]);

  /* The Mac's menu bar belongs on screen only while Blue is in front. */
  if (![NSApp isActive] && !open && !buttonDown)
    {
      [bar orderOut: nil];
      for (int i = 0; i < LEVELS; i++)
        {
          [drops[i] orderOut: nil];
        }
      return;
    }
  [self show: NSMakeRect(0, 0, width, barHeight ?: 20) in: bar];
  /* Each open menu's rectangle starts its entry. */
  for (unsigned off = 28; off <= open && shown < LEVELS; off += 28)
    {
      int top = (int16_t)BlueGuestRead(save + off, 2), left = (int16_t)BlueGuestRead(save + off + 2, 2);
      int bottom = (int16_t)BlueGuestRead(save + off + 4, 2), right = (int16_t)BlueGuestRead(save + off + 6, 2);

      if (bottom > top && right > left)
        {
          [self show: NSMakeRect(left, top, right - left, bottom - top)
                  in: drops[shown++]];
        }
    }
  while (shown < LEVELS)
    {
      [drops[shown++] orderOut: nil];
    }
}

@end
