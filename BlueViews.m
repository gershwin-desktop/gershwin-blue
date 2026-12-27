/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueViews.h"
#import "BlueScreenView.h"
#import "BlueKeyboard.h"
#import "BlueGuest.h"
#import "BlueBackends.h"

#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <unistd.h>

NSString * const BlueViewModesDefault = @"BlueViewModes";
NSString * const BlueViewDefault = @"BlueView";
NSString * const BlueViewSeparate = @"separate";
NSString * const BlueViewWindow = @"window";
NSString * const BlueViewFullScreen = @"fullscreen";

/* How long the bar stays open on entering full screen, and after the pointer
   has left it. */
#define SHOWN 5.0
#define LINGER 0.8

enum { TabWidth = 96, TabHeight = 12, BarHeight = 58, ButtonWidth = 150,
       Gap = 8 };

static Display *dpy;

/* Keys are the guest's, but for the one way out. */
@interface BlueViewKeysWindow : NSWindow
@property (copy) void (^leaveFull)(void);
@end

@implementation BlueViewKeysWindow
- (BOOL) guestKey: (NSEvent *)event
{
  NSUInteger both = NSControlKeyMask | NSCommandKeyMask;

  if ([event type] == NSKeyDown && ([event modifierFlags] & both) == both
      && [[[event charactersIgnoringModifiers] lowercaseString]
           isEqualToString: @"f"])
    {
      /* The guest saw Control and Command go down, maybe not come up. */
      BlueKeyboardReleaseAll();
      _leaveFull();
      return YES;
    }
  BlueKeyboardEvent(event);
  return YES;
}

- (BOOL) performKeyEquivalent: (NSEvent *)event
{
  return [event type] == NSKeyDown ? [self guestKey: event] : NO;
}

- (void) sendEvent: (NSEvent *)event
{
  NSEventType type = [event type];

  if (type == NSKeyDown || type == NSKeyUp || type == NSFlagsChanged)
    {
      [self guestKey: event];
      return;
    }
  [super sendEvent: event];
}
@end

/* The tab hanging from the top edge, or the bar it opens into. */
@interface BlueExitBar : NSView
@property BOOL open;
@end

@implementation BlueExitBar
- (BOOL) acceptsFirstMouse: (NSEvent *)event
{
  return YES;
}

- (void) drawRect: (NSRect)rect
{
  NSRect b = [self bounds];

  /* The top corners are off the view, so only the lower ones are round. */
  b.size.height += 8;
  NSBezierPath *path = [NSBezierPath
    bezierPathWithRoundedRect: NSInsetRect(b, 0.5, 0.5) xRadius: 7 yRadius: 7];

  [[NSColor colorWithCalibratedWhite: 0.88 alpha: 1] set];
  [path fill];
  [[NSColor colorWithCalibratedWhite: 0.3 alpha: 1] set];
  [path stroke];
  if (!_open)
    {
      NSBezierPath *arrow = [NSBezierPath bezierPath];
      CGFloat x = NSMidX([self bounds]);

      [arrow moveToPoint: NSMakePoint(x - 7, 8)];
      [arrow lineToPoint: NSMakePoint(x + 7, 8)];
      [arrow lineToPoint: NSMakePoint(x, 3)];
      [arrow closePath];
      [arrow fill];
      return;
    }
  NSString *hint = NSLocalizedString(@"Control-Command-F also exits", @"");
  NSDictionary *look = @{
    NSFontAttributeName: [NSFont systemFontOfSize:
                            [NSFont smallSystemFontSize]],
    NSForegroundColorAttributeName: [NSColor blackColor] };
  NSSize size = [hint sizeWithAttributes: look];

  [hint drawAtPoint: NSMakePoint(NSMidX([self bounds]) - size.width / 2, 6)
     withAttributes: look];
}

- (void) mouseDown: (NSEvent *)event
{
  _open = YES;
}
@end

@interface BlueViews () <NSWindowDelegate>
@end

@implementation BlueViews
{
  BlueViewKeysWindow *window;
  BlueScreenView *screen;
  BlueExitBar *bar;
  NSArray *buttons;
  NSTimer *timer;
  BOOL separate, full;
  NSRect windowed;          /* where the window was before full screen */
  NSTimeInterval openUntil, asked;
  void (^leave)(NSString *view);
}

- (instancetype) initWithSeparateWindows: (BOOL)yes
                                   leave: (void (^)(NSString *view))then
{
  if ((self = [super init]))
    {
      separate = yes;
      leave = [then copy];
      if (dpy == NULL)
        {
          dpy = XOpenDisplay(NULL);
        }
    }
  return self;
}

- (NSWindow *) window
{
  return window;
}

/* The guest's screen size, in points here. */
- (NSSize) guestSize
{
  int width = 0, height = 0;

  blueEmu->Lock();
  blueEmu->Screen(&width, &height);
  blueEmu->Unlock();
  if (width <= 0)
    {
      NSSize host = [[NSScreen mainScreen] frame].size;

      return NSMakeSize(host.width / BlueScale(), host.height / BlueScale());
    }
  return NSMakeSize(width, height);
}

- (NSButton *) button: (NSString *)title view: (NSString *)view
{
  NSButton *button = [[NSButton alloc] initWithFrame: NSZeroRect];

  [button setTitle: title];
  [button setTarget: self];
  [button setAction: @selector(pressed:)];
  [[button cell] setRepresentedObject: view];
  [bar addSubview: button];
  return button;
}

- (void) build
{
  NSSize guest = [self guestSize];
  NSRect room = [[NSScreen mainScreen] visibleFrame];
  CGFloat fit = MIN(1.0, MIN(0.9 * NSWidth(room) / BlueScale() / guest.width,
                             0.9 * NSHeight(room) / BlueScale() / guest.height));
  /* A titled window takes the size of its content in points. */
  CGFloat points = fit * BlueScale() / BlueHostScale();
  NSRect content = NSMakeRect(0, 0, floor(guest.width * points),
                              floor(guest.height * points));

  window = [[BlueViewKeysWindow alloc]
    initWithContentRect: content
              styleMask: NSTitledWindowMask | NSClosableWindowMask
                         | NSMiniaturizableWindowMask | NSResizableWindowMask
                backing: NSBackingStoreBuffered
                  defer: NO];
  [window setTitle: @"Blue Environment"];
  [window setReleasedWhenClosed: NO];
  [window setDelegate: self];
  [window setAcceptsMouseMovedEvents: YES];
  [window setMinSize: NSMakeSize(320, 240)];
  __weak BlueViews *weakSelf = self;
  [window setLeaveFull: ^{ [weakSelf toggle]; }];

  screen = [[BlueScreenView alloc] initWithFrame: content];
  [window setContentView: screen];
  [window makeFirstResponder: screen];
  [screen start];

  bar = [[BlueExitBar alloc] initWithFrame: NSZeroRect];
  NSMutableArray *made = [NSMutableArray array];

  [made addObject: [self button: NSLocalizedString(@"Exit Full Screen", @"")
                           view: BlueViewWindow]];
  if (separate)
    {
      [made addObject: [self button: NSLocalizedString(@"Separate Windows", @"")
                               view: BlueViewSeparate]];
    }
  [made addObject: [self button: NSLocalizedString(@"Minimize", @"") view: nil]];
  buttons = made;
  [window center];
  [[NSNotificationCenter defaultCenter] addObserver: self
    selector: @selector(activated:)
        name: NSApplicationDidBecomeActiveNotification object: nil];
}

- (void) toggle
{
  leave(full ? BlueViewWindow : BlueViewFullScreen);
}

- (void) pressed: (id)sender
{
  NSString *view = [[sender cell] representedObject];

  if (view == nil)
    {
      openUntil = 0;
      [bar setOpen: NO];
      [window miniaturize: nil];
      return;
    }
  /* Not from in here: this may close the window the button is in. */
  [self performSelector: @selector(leaveFor:) withObject: view afterDelay: 0];
}

- (void) leaveFor: (NSString *)view
{
  leave(view);
}

- (void) layoutBar
{
  NSSize size = [screen bounds].size;
  CGFloat width = [bar open]
    ? [buttons count] * (ButtonWidth + Gap) + Gap : TabWidth;
  CGFloat height = [bar open] ? BarHeight : TabHeight;
  NSRect frame = NSMakeRect(floor((size.width - width) / 2),
                            size.height - height, width, height);

  if (NSEqualRects(frame, [bar frame]))
    {
      return;
    }
  [bar setFrame: frame];
  for (NSUInteger i = 0; i < [buttons count]; i++)
    {
      NSButton *button = [buttons objectAtIndex: i];

      [button setFrame: NSMakeRect(Gap + i * (ButtonWidth + Gap), 24,
                                   ButtonWidth, 26)];
      [button setHidden: ![bar open]];
    }
  [screen setNeedsDisplay: YES];
}

/* Asks the window manager, as a pager does. */
static void Ask(const char *what, Window window, long first, long second)
{
  XEvent e = { .xclient = { .type = ClientMessage, .window = window,
                            .format = 32 } };

  e.xclient.message_type = XInternAtom(dpy, what, False);
  e.xclient.data.l[0] = first;
  e.xclient.data.l[1] = second;
  XSendEvent(dpy, DefaultRootWindow(dpy), False,
             SubstructureRedirectMask | SubstructureNotifyMask, &e);
  XFlush(dpy);
}

/* The first value of a property, or 0. */
static unsigned long Property(Window w, const char *name, Atom type,
                              unsigned long wanted)
{
  Atom actual;
  int format;
  unsigned long n = 0, left, first = 0;
  unsigned char *value = NULL;

  if (XGetWindowProperty(dpy, w, XInternAtom(dpy, name, False), 0, 32, False,
                         type, &actual, &format, &n, &left, &value) == Success
      && value != NULL)
    {
      for (unsigned long i = 0; i < n; i++)
        {
          unsigned long v = ((unsigned long *)value)[i];

          if (i == 0 && wanted == 0)
            {
              first = v;
            }
          else if (wanted != 0 && v == wanted)
            {
              first = v;
            }
        }
    }
  if (value)
    {
      XFree(value);
    }
  return first;
}

static int Ignore(Display *d, XErrorEvent *e)
{
  return 0;
}

/*
 * Has the window manager keep the window full screen only while Blue is the
 * application in use: full screen it stays over every other window, so another
 * one picked with Alt-Tab, say, would stay hidden behind it.
 */
- (void) reconcile: (NSTimeInterval)time
{
  Window w = (Window)(uintptr_t)[window windowRef];
  int (*old)(Display *, XErrorEvent *);

  if (time - asked < 0.5 || [window isMiniaturized] || ![window isVisible])
    {
      return;
    }
  XSync(dpy, False);
  old = XSetErrorHandler(Ignore);       /* the other window may just close */
  Window active = Property(DefaultRootWindow(dpy), "_NET_ACTIVE_WINDOW",
                           XA_WINDOW, 0);
  unsigned long pid = active ? Property(active, "_NET_WM_PID", XA_CARDINAL, 0)
                             : 0;
  BOOL elsewhere = pid != 0 && pid != (unsigned long)getpid();
  Atom fullscreen = XInternAtom(dpy, "_NET_WM_STATE_FULLSCREEN", False);
  BOOL is = Property(w, "_NET_WM_STATE", XA_ATOM, fullscreen) != 0;

  if (is != (full && !elsewhere))
    {
      asked = time;
      Ask("_NET_WM_STATE", w, is ? 0 : 1, fullscreen);
      if (is && elsewhere)
        {
          /* It was raised while this one still stayed over everything. */
          NSNumber *other = [NSNumber numberWithUnsignedLong: active];

          /* The window manager gives this one up in its own time. */
          [self performSelector: @selector(raise:) withObject: other
                     afterDelay: 0.4];
          [self performSelector: @selector(raise:) withObject: other
                     afterDelay: 1.2];
        }
    }
  XSync(dpy, False);
  XSetErrorHandler(old);
  [bar setHidden: elsewhere];
}

- (void) raise: (NSNumber *)other
{
  int (*old)(Display *, XErrorEvent *) = XSetErrorHandler(Ignore);

  Window w = [other unsignedLongValue], root, parent = None, *children = NULL;
  unsigned n = 0;

  /* Its frame: what stacks against this one. */
  while (XQueryTree(dpy, w, &root, &parent, &children, &n))
    {
      if (children)
        {
          XFree(children);
          children = NULL;
        }
      if (parent == root || parent == None)
        {
          XRaiseWindow(dpy, w);
          break;
        }
      w = parent;
    }
  XSync(dpy, False);
  XSetErrorHandler(old);
}

- (void) tick: (NSTimer *)t
{
  NSTimeInterval time = [NSDate timeIntervalSinceReferenceDate];

  [self reconcile: time];
  if (!full)
    {
      return;
    }
  NSPoint p = [screen pointer];
  NSRect near = [bar open] ? NSInsetRect([bar frame], -20, -20) : [bar frame];

  near.size.height += 4;                /* the very edge counts */
  if (NSPointInRect(p, near))
    {
      openUntil = MAX(openUntil, time + LINGER);
    }
  if ([bar open] != (time < openUntil))
    {
      [bar setOpen: time < openUntil];
      [bar setNeedsDisplay: YES];
    }
  [self layoutBar];
}

- (void) show: (BOOL)yes
{
  if (window == nil)
    {
      [self build];
    }
  if (yes && !full)
    {
      windowed = [window frame];
      [screen addSubview: bar];
      [bar setOpen: YES];
      openUntil = [NSDate timeIntervalSinceReferenceDate] + SHOWN;
      [self layoutBar];
    }
  else if (!yes && full)
    {
      [bar removeFromSuperview];
    }
  BOOL back = !yes && full;

  full = yes;
  asked = 0;
  [NSApp activateIgnoringOtherApps: YES];
  [window makeKeyAndOrderFront: nil];
  [self reconcile: [NSDate timeIntervalSinceReferenceDate]];
  if (back)
    {
      /* Once the window manager has given the window up. */
      [self performSelector: @selector(restoreFrame) withObject: nil
                 afterDelay: 0.3];
    }
  if (timer == nil)
    {
      timer = [NSTimer scheduledTimerWithTimeInterval: 0.1 target: self
        selector: @selector(tick:) userInfo: nil repeats: YES];
    }
}

- (void) restoreFrame
{
  if (!full)
    {
      [window setFrame: windowed display: YES];
    }
}

- (void) bringBack
{
  if ([window isMiniaturized])
    {
      [window deminiaturize: nil];
    }
  [NSApp activateIgnoringOtherApps: YES];
  [window makeKeyAndOrderFront: nil];
  Ask("_NET_ACTIVE_WINDOW", (Window)(uintptr_t)[window windowRef], 2,
      CurrentTime);
  asked = 0;
}

- (void) activated: (NSNotification *)note
{
  if ([window isMiniaturized])
    {
      [self bringBack];
    }
}

- (void) close
{
  [[NSNotificationCenter defaultCenter] removeObserver: self];
  [NSObject cancelPreviousPerformRequestsWithTarget: self];
  [timer invalidate];
  timer = nil;
  [screen stop];
  [window setDelegate: nil];
  [window close];
  window = nil;
}

- (BOOL) windowShouldClose: (id)sender
{
  if (!separate)
    {
      return YES;
    }
  [self performSelector: @selector(leaveFor:) withObject: BlueViewSeparate
             afterDelay: 0];
  return NO;
}
@end
