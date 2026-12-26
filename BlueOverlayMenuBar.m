/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueOverlayMenuBar.h"
#import "BlueGuest.h"

#include <X11/Xlib.h>

#define SHOT_PATH [NSTemporaryDirectory() stringByAppendingPathComponent: @"blue-shot.bmp"]

static Display *dpy;

static NSPoint GuestPointer(void)
{
  NSPoint p = [NSEvent mouseLocation];
  return NSMakePoint(p.x, NSHeight([[NSScreen mainScreen] frame]) - p.y);
}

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
  NSPoint p = GuestPointer();
  BlueGuestPress(p.x, p.y);
  buttonDown = YES;
}

- (void) mouseDragged: (NSEvent *)event
{
  NSPoint p = GuestPointer();
  BlueGuestMouse(p.x, p.y);
}

- (void) mouseUp: (NSEvent *)event
{
  NSPoint p = GuestPointer();
  BlueGuestMouse(p.x, p.y);
  BlueGuestCommand(@"up");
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
  NSWindow *bar, *drop;
  NSTimer *timer;
}

- (void) start
{
  if (dpy == NULL)
    {
      dpy = XOpenDisplay(NULL);
    }
  bar = GuestWindow();
  drop = GuestWindow();
  timer = [NSTimer scheduledTimerWithTimeInterval: 0.1 target: self
    selector: @selector(overlayTick:) userInfo: nil repeats: YES];
}

- (void) stop
{
  [timer invalidate];
  [bar close];
  [drop close];
}

- (void) show: (NSRect)guestRect in: (NSWindow *)window from: (NSData *)bmp
{
  BlueGuestView *view = [window contentView];
  CGFloat screen = NSHeight([[NSScreen mainScreen] frame]);
  NSRect frame = NSMakeRect(NSMinX(guestRect), screen - NSMaxY(guestRect),
                            NSWidth(guestRect), NSHeight(guestRect));

  [view setRep: BlueGuestCrop(bmp, guestRect)];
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
  BOOL open = save != 0 && BlueGuestRead(save, 2) != 0;

  if (open || buttonDown)
    {
      NSPoint p = GuestPointer();
      BlueGuestMouse(p.x, p.y);
    }
  BlueGuestCommand([@"shot " stringByAppendingString: SHOT_PATH]);
  NSData *bmp = [NSData dataWithContentsOfFile: SHOT_PATH];
  CGFloat width = NSWidth([[NSScreen mainScreen] frame]);

  [self show: NSMakeRect(0, 0, width, barHeight ?: 20) in: bar from: bmp];
  if (open)
    {
      /* The first open menu: its rectangle starts its 28-byte entry. */
      int top = (int16_t)BlueGuestRead(save + 28, 2), left = (int16_t)BlueGuestRead(save + 30, 2);
      int bottom = (int16_t)BlueGuestRead(save + 32, 2), right = (int16_t)BlueGuestRead(save + 34, 2);

      if (bottom > top && right > left)
        {
          [self show: NSMakeRect(left, top, right - left, bottom - top)
                  in: drop from: bmp];
          return;
        }
    }
  [drop orderOut: nil];
}

@end
