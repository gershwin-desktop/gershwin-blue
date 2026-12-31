/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueOverlayMenuBar.h"
#import "BlueGuest.h"
#import "BlueGuestMenus.h"
#import "BlueBackends.h"
#import "BlueKeyboard.h"

#include <X11/Xlib.h>
#include <X11/Xatom.h>
#include <X11/keysym.h>

/* The menu in the menu bar and the submenus open from it. */
#define LEVELS 5
/* The width, in Mac pixels, of the button that leads back to Gershwin. */
#define BACK 96

static Display *dpy;
/* Its own connection, which only ever hears of the grabbed key. */
static Display *keys;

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

/* The button in the Mac's menu bar that brings Gershwin's back.  Drawn here:
   it is the one thing on the bar that is not the Mac's. */
@interface BlueBackView : NSView
@end

@implementation BlueBackView
- (void) drawRect: (NSRect)rect
{
  NSRect b = NSInsetRect([self bounds], 0.5, 0.5);
  NSBezierPath *path = [NSBezierPath
    bezierPathWithRoundedRect: b xRadius: 4 yRadius: 4];
  NSString *title = @"Gershwin Menu";
  NSDictionary *look = @{
    NSFontAttributeName: [NSFont systemFontOfSize: NSHeight(b) * 0.62],
    NSForegroundColorAttributeName: [NSColor blackColor] };
  NSSize size = [title sizeWithAttributes: look];

  [[NSColor colorWithCalibratedWhite: 0.98 alpha: 1] set];
  [path fill];
  [[NSColor colorWithCalibratedWhite: 0.35 alpha: 1] set];
  [path stroke];
  [title drawAtPoint: NSMakePoint(NSMidX(b) - size.width / 2,
                                  NSMidY(b) - size.height / 2)
      withAttributes: look];
}

- (BOOL) acceptsFirstMouse: (NSEvent *)event
{
  return YES;
}

- (void) mouseDown: (NSEvent *)event
{
}

- (void) mouseUp: (NSEvent *)event
{
  if (NSPointInRect([self convertPoint: [event locationInWindow] fromView: nil],
                    [self bounds]))
    {
      /* Not from in here: this closes the window the view is in. */
      [[NSApp delegate] performSelector: @selector(useGershwinMenuBar:)
                             withObject: nil afterDelay: 0];
    }
}
@end

/* Where the button goes: the right end of the rightmost stretch of the bar,
   wide enough for it, that looks like the bar's bare left margin. */
static int BackLeft(int barHeight)
{
  int width = 0, height = 0, left = -1;

  blueEmu->Lock();
  const uint32_t *screen = blueEmu->Screen(&width, &height);
  int d = screen != NULL ? BlueGuestDensity() : 1;
  int stride = width;

  width /= d;
  height /= d;
  if (screen && width > 16 && height >= barHeight)
    {
      int run = 0;

      for (int x = width - 12; x > 0 && left < 0; x--)
        {
          BOOL bare = YES;

          for (int y = 1; y < barHeight - 2 && bare; y++)
            {
              bare = screen[y * d * stride + x * d]
                == screen[y * d * stride + 12 * d];
            }
          run = bare ? run + 1 : 0;
          if (run == BACK + 16)
            {
              left = x + 8;
            }
        }
    }
  blueEmu->Unlock();
  return left >= 0 ? left : (width - BACK) / 2;
}

static int ignoreError(Display *d, XErrorEvent *e)
{
  return 0;
}

/* Control-Command-M, whatever has the keyboard, in case the bar is no help.
   Command is the left Alt key; the lock keys must not matter. */
static void GrabBackKey(BOOL grab)
{
  if (keys == NULL)
    {
      return;
    }
  Window root = DefaultRootWindow(keys);
  int code = XKeysymToKeycode(keys, XK_m);
  int (*old)(Display *, XErrorEvent *);

  XSync(keys, False);
  old = XSetErrorHandler(ignoreError);   /* someone else may have the key */
  for (int i = 0; i < 4; i++)
    {
      unsigned mods = ControlMask | Mod1Mask
        | (i & 1 ? LockMask : 0) | (i & 2 ? Mod2Mask : 0);

      if (grab)
        {
          XGrabKey(keys, code, mods, root, False, GrabModeAsync, GrabModeAsync);
        }
      else
        {
          XUngrabKey(keys, code, mods, root);
        }
    }
  XSync(keys, False);
  XSetErrorHandler(old);
}

static NSWindow *GuestWindow(NSView *view)
{
  NSWindow *w = [[NSWindow alloc] initWithContentRect: NSMakeRect(0, 0, 10, 10)
                                            styleMask: NSBorderlessWindowMask
                                              backing: NSBackingStoreBuffered
                                                defer: NO];
  [w setContentView: view];
  [w setLevel: NSScreenSaverWindowLevel];
  [w setReleasedWhenClosed: NO];
  /* The window manager keeps windows below Menu; step around it. */
  XSetWindowAttributes a = { .override_redirect = True };
  XChangeWindowAttributes(dpy, (Window)(uintptr_t)[w windowRef],
                          CWOverrideRedirect, &a);
  XSync(dpy, False);
  return w;
}

/* A guest that is going down, or has not drawn yet, shows black there. */
static BOOL Black(NSBitmapImageRep *rep)
{
  const uint8_t *p = [rep bitmapData];
  NSInteger n = [rep pixelsWide] * [rep pixelsHigh];

  for (NSInteger i = 0; i < n; i++, p += 4)
    {
      if (p[0] > 8 || p[1] > 8 || p[2] > 8)
        {
          return NO;
        }
    }
  return YES;
}

/* Gone from the screen at once: Blue may be busy, or about to exit, before
   GNUstep passes the request on. */
static void Hide(NSWindow *window)
{
  Window w = (Window)(uintptr_t)[window windowRef];

  [window orderOut: nil];
  XUnmapWindow(dpy, w);
  XSync(dpy, False);
}

/* Tells Gershwin's menu bar that the Mac's lies over it, or no longer does, so
   that it gets out of the way: the window named is destroyed if Blue dies,
   which counts as no longer.  The property is only taken back while it still
   names this window, not that of another environment. */
static void Cover(NSWindow *window, BOOL cover)
{
  Atom property = XInternAtom(dpy, "_GERSHWIN_MENU_BAR_COVERED", False);
  Window root = DefaultRootWindow(dpy);
  Window w = (Window)(uintptr_t)[window windowRef];

  if (cover)
    {
      XChangeProperty(dpy, root, property, XA_WINDOW, 32, PropModeReplace,
                      (unsigned char *)&w, 1);
    }
  else
    {
      Atom type = None;
      int format = 0;
      unsigned long count = 0, rest = 0;
      unsigned char *data = NULL;

      if (XGetWindowProperty(dpy, root, property, 0, 1, False, XA_WINDOW,
                             &type, &format, &count, &rest, &data) == Success
          && count == 1 && *(Window *)data == w)
        {
          XDeleteProperty(dpy, root, property);
        }
      if (data != NULL)
        {
          XFree(data);
        }
    }
  XFlush(dpy);
}

@implementation BlueOverlayMenuBar
{
  NSWindow *bar, *drops[LEVELS], *back;
  NSTimer *timer;
  BOOL hidden, covering;
}

- (void) cover: (BOOL)cover
{
  if (cover != covering)
    {
      covering = cover;
      Cover(bar, cover);
    }
}

- (void) hideAll
{
  [self cover: NO];
  Hide(back);
  Hide(bar);
  for (int i = 0; i < LEVELS; i++)
    {
      Hide(drops[i]);
    }
}

- (void) setHidden: (BOOL)hide
{
  hidden = hide;
  if (hide)
    {
      [self hideAll];
    }
}

- (void) start
{
  if (dpy == NULL)
    {
      dpy = XOpenDisplay(NULL);
      keys = XOpenDisplay(NULL);
    }
  NSRect any = NSMakeRect(0, 0, 10, 10);

  bar = GuestWindow([[BlueGuestView alloc] initWithFrame: any]);
  for (int i = 0; i < LEVELS; i++)
    {
      drops[i] = GuestWindow([[BlueGuestView alloc] initWithFrame: any]);
    }
  back = GuestWindow([[BlueBackView alloc] initWithFrame: any]);
  [[back contentView] setToolTip: @"Control-Command-M does the same."];
  GrabBackKey(YES);
  timer = [NSTimer scheduledTimerWithTimeInterval: 0.1 target: self
    selector: @selector(overlayTick:) userInfo: nil repeats: YES];
}

- (void) stop
{
  GrabBackKey(NO);
  [timer invalidate];
  [self hideAll];
  [back close];
  [bar close];
  for (int i = 0; i < LEVELS; i++)
    {
      [drops[i] close];
    }
}

- (void) show: (NSRect)guestRect in: (NSWindow *)window
{
  BlueGuestView *view = [window contentView];
  NSRect frame = BlueHostFrame(guestRect);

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

/* The button, over the bar. */
- (void) showBack: (int)barHeight
{
  NSRect frame = BlueHostFrame(NSMakeRect(BackLeft(barHeight), 1,
                                          BACK, barHeight - 3));

  if (NSEqualRects([back frame], frame) == NO || [back isVisible] == NO)
    {
      [back setFrame: frame display: NO];
      [back orderFrontRegardless];
      [[back contentView] setNeedsDisplay: YES];
    }
  XRaiseWindow(dpy, (Window)(uintptr_t)[back windowRef]);
  XFlush(dpy);
}

- (void) overlayTick: (NSTimer *)tick
{
  while (keys && XPending(keys))
    {
      XEvent e;

      XNextEvent(keys, &e);
      if (e.type == KeyPress)
        {
          /* The Mac saw Control and Command go down, maybe not come up. */
          BlueKeyboardReleaseAll();
          [[NSApp delegate] performSelector: @selector(useGershwinMenuBar:)
                                 withObject: nil afterDelay: 0];
          return;
        }
    }

  unsigned barHeight = BlueGuestRead(0x0baa, 2);
  uint32_t save = BlueGuestRead(BlueGuestRead(0x0b5c, 4) & 0x7fffffff, 4) & 0x7fffffff;
  /* The offset of the deepest open menu's 28-byte entry; 0 with none open. */
  unsigned open = save != 0 && !BlueGuestOldMenus() ? BlueGuestRead(save, 2) : 0;
  int shown = 0;

  if (open || buttonDown)
    {
      NSPoint p = BlueGuestPointer();
      blueEmu->MouseMove(p.x, p.y);
    }
  int width = 0, height = 0;

  BlueGuestSize(&width, &height);

  /* The Mac's menu bar belongs on screen only while Blue is in front. */
  if (hidden || (![NSApp isActive] && !open && !buttonDown)
      || Black(BlueGuestCrop(NSMakeRect(0, 0, width, barHeight ?: 20))))
    {
      [self hideAll];
      return;
    }
  [self show: NSMakeRect(0, 0, width, barHeight ?: 20) in: bar];
  [self showBack: barHeight ?: 20];
  [self cover: YES];
  if (BlueGuestOldMenus())
    {
      NSRect r = buttonDown ? BlueGuestOldOpenMenu() : NSZeroRect;

      if (!NSIsEmptyRect(r))
        {
          [self show: r in: drops[shown++]];
        }
    }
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
