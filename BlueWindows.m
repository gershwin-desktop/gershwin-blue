/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueWindows.h"
#import "BlueFiles.h"
#import "BlueGuest.h"
#import "BlueGuestMenus.h"
#import "BlueKeyboard.h"
#import "BluePointer.h"
#import "BlueScroll.h"
#import "BlueIdentity.h"
#import "BlueBackends.h"

#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <unistd.h>

#define MAX_WINDOWS 64

static NSUInteger count;
static Display *dpy;
/* When a click was let go: the window manager then raises what it sees fit,
   so the Mac's order has to be put back a moment later. */
static NSTimeInterval clicked;
/* A window being moved by its title bar, and after that until the Mac has
   moved it too: "stale" is where the Mac still says it is, up to "settle". */
static BOOL moving;
static uint32_t moved;
static NSRect stale;
static NSTimeInterval settle;

NSString * const BlueNativeFramesDefault = @"BlueNativeFrames";

/* Where the Mac's WindowRecord keeps what the list of windows leaves out. */
enum { WRKind = 0x6c, WRGoAway = 0x70, WRZoom = 0x71, WRContRgn = 0x76 };

/* The part of the Mac screen a window's content covers. */
static BOOL ReadContent(uint32_t address, NSRect *content)
{
  uint32_t handle = BlueGuestRead(address + WRContRgn, 4) & 0x7fffffff;
  uint32_t region = handle ? BlueGuestRead(handle, 4) & 0x7fffffff : 0;

  if (region == 0)
    {
      return NO;
    }
  int top = (int16_t)BlueGuestRead(region + 2, 2);
  int left = (int16_t)BlueGuestRead(region + 4, 2);
  int bottom = (int16_t)BlueGuestRead(region + 6, 2);
  int right = (int16_t)BlueGuestRead(region + 8, 2);

  *content = NSMakeRect(left, top, right - left, bottom - top);
  return right > left && bottom > top;
}

static BOOL ButtonHeld(void)
{
  Window root, child;
  int rx, ry, x, y;
  unsigned mask = 0;

  XQueryPointer(dpy, DefaultRootWindow(dpy), &root, &child, &rx, &ry, &x, &y,
                &mask);
  return (mask & Button1Mask) != 0;
}

/* The window the root window holds: a framed window's frame, else itself. */
static Window TopLevel(Window w)
{
  for (;;)
    {
      Window root, parent = None, *children = NULL;
      unsigned n = 0;

      if (!XQueryTree(dpy, w, &root, &parent, &children, &n))
        {
          return w;
        }
      if (children)
        {
          XFree(children);
        }
      if (parent == root || parent == None)
        {
          return w;
        }
      w = parent;
    }
}

NSUInteger BlueWindowsCount(void)
{
  return count;
}

/* The Mac's frontmost windows are the highlighted ones; floating palettes
   sit above them. */
static BOOL IsInFront(uint32_t address)
{
  BlueEmuWindow list[MAX_WINDOWS];

  blueEmu->Lock();
  int n = blueEmu->Windows(list, MAX_WINDOWS);
  blueEmu->Unlock();
  for (int i = 0; i < n; i++)
    {
      if (list[i].address == address)
        {
          return list[i].hilited || list[i].floating;
        }
    }
  return NO;
}

/* The lowest Dock or menu bar on the screen, or None. */
static Window LowestDock(Display *dpy)
{
  Atom type = XInternAtom(dpy, "_NET_WM_WINDOW_TYPE", False);
  Atom dock = XInternAtom(dpy, "_NET_WM_WINDOW_TYPE_DOCK", False);
  Window root, parent, *children = NULL, found = None;
  unsigned count = 0;

  if (!XQueryTree(dpy, DefaultRootWindow(dpy), &root, &parent,
                  &children, &count))
    {
      return None;
    }
  for (unsigned i = 0; i < count && found == None; i++)   /* bottom first */
    {
      Atom actual;
      int format;
      unsigned long n = 0, left;
      unsigned char *value = NULL;
      XWindowAttributes a;

      if (XGetWindowProperty(dpy, children[i], type, 0, 1, False, XA_ATOM,
                             &actual, &format, &n, &left, &value) == Success
          && n == 1 && *(Atom *)value == dock
          && XGetWindowAttributes(dpy, children[i], &a)
          && a.map_state == IsViewable)
        {
          found = children[i];
        }
      if (value)
        {
          XFree(value);
        }
    }
  if (children)
    {
      XFree(children);
    }
  return found;
}

/*
 * To the front of the ordinary windows.  The window manager keeps those just
 * below the Dock, so a window raised over everything would stay over every
 * application's windows, whichever of them is in use.
 */
static void RaiseBelowDock(Display *dpy, Window window, Window dock)
{
  if (dock == None)
    {
      XRaiseWindow(dpy, window);
      return;
    }
  XWindowChanges c = { .sibling = dock, .stack_mode = Below };

  XConfigureWindow(dpy, window, CWSibling | CWStackMode, &c);
}

/*
 * Has the window manager list this one in its window overview and in
 * Alt-Tab, which without a frame of its own it would not.
 */
static void SetListed(NSWindow *window, BOOL listed)
{
  Window w = (Window)(uintptr_t)[window windowRef];
  Atom atom = XInternAtom(dpy, "_GERSHWIN_DOCUMENT_WINDOW", False);
  long yes = 1;

  if (listed)
    {
      XChangeProperty(dpy, w, atom, XA_CARDINAL, 32, PropModeReplace,
                      (unsigned char *)&yes, 1);
    }
  else
    {
      XDeleteProperty(dpy, w, atom);
    }
}

/* The window the desktop has made active, or None. */
static Window ActiveWindow(void)
{
  Atom actual;
  int format;
  unsigned long n = 0, left;
  unsigned char *value = NULL;
  Window active = None;

  if (XGetWindowProperty(dpy, DefaultRootWindow(dpy),
                         XInternAtom(dpy, "_NET_ACTIVE_WINDOW", False), 0, 1,
                         False, XA_WINDOW, &actual, &format, &n, &left,
                         &value) == Success && n == 1)
    {
      active = *(Window *)value;
    }
  if (value)
    {
      XFree(value);
    }
  return active;
}

/* A panel of Blue's own, such as Preferences, which raising the guest's
   windows would cover. */
static NSWindow *OpenPanel(void)
{
  for (NSWindow *w in [NSApp windows])
    {
      if ([w isVisible] && [w level] == NSFloatingWindowLevel)
        {
          return w;
        }
    }
  return nil;
}

@interface BlueWindow : NSWindow
{
@public
  uint32_t address, layer, version;
  int contentTop;
  BOOL floating, hilited;
  BOOL dragged;    /* the button is down in it, so it stays where it is put */
  NSRect reported; /* where the Mac last said it is */

  /* With a Gershwin frame, which shows the content alone: */
  BOOL framed, zoomable;
  NSRect outer, part;    /* the Mac window and its content, on the Mac screen */
  NSRect wanted;         /* where the Mac has the content, in host pixels */
  NSRect seen;           /* where the window manager then put it */
  NSTimeInterval setAt;  /* when it was last placed; 0 once that is over */
  BOOL adjusting;        /* being moved or resized by its frame */
  BOOL fitted;           /* asked once to fit where it can be shown */
  NSTimeInterval closing; /* when its close button was pressed */
  NSTimeInterval made;    /* when this one was made */
}
/* The close button of the frame. */
@property (copy) void (^closeAsked)(void);
@end

@implementation BlueWindow
/* Borderless windows refuse, and then no keys would arrive. */
- (BOOL) canBecomeKeyWindow
{
  return YES;
}

- (BOOL) canBecomeMainWindow
{
  return YES;
}

/* The Mac closes its window, after asking what it has to. */
- (void) performClose: (id)sender
{
  if (_closeAsked)
    {
      _closeAsked();
    }
}

/* Command keys are the Mac's, not Blue's menu's. */
- (BOOL) performKeyEquivalent: (NSEvent *)event
{
  if ([event type] == NSKeyDown)
    {
      BlueKeyboardEvent(event);
    }
  return YES;
}

- (void) sendEvent: (NSEvent *)event
{
  NSEventType type = [event type];

  if (type == NSKeyDown || type == NSKeyUp || type == NSFlagsChanged)
    {
      BlueKeyboardEvent(event);
      return;
    }
  [super sendEvent: event];
}
@end

static void Front(uint32_t address, uint32_t layer)
{
  if (!IsInFront(address))
    {
      blueEmu->SelectWindow(address, layer);
      for (int i = 0; i < 20 && !IsInFront(address); i++)
        {
          usleep(30000);
        }
    }
}

static void BringToFront(BlueWindow *window)
{
  Front(window->address, window->layer);
}

static void ScrollLines(uint32_t address, uint32_t layer, NSPoint point,
                        CGFloat wheel[2])
{
  NSRect content;

  if (!ReadContent(address, &content))
    {
      return;
    }
  for (int way = 0; way < 2; way++)
    {
      /* A notch is one step, and scrolls a few lines. */
      int lines = MAX(-9, MIN(9, (int)(3 * wheel[way])));

      if (lines != 0)
        {
          wheel[way] = 0;
          Front(address, layer);
          BlueScroll(address, content, point, way == 1, lines);
        }
    }
}

void BlueScrollAt(NSPoint point, CGFloat wheel[2])
{
  BlueEmuWindow list[MAX_WINDOWS];

  blueEmu->Lock();
  int n = blueEmu->Windows(list, MAX_WINDOWS);
  blueEmu->Unlock();
  for (int i = 0; i < n; i++)    /* front first */
    {
      if (NSPointInRect(point, NSMakeRect(list[i].x, list[i].y,
                                          list[i].w, list[i].h)))
        {
          if (!list[i].floating)
            {
              ScrollLines(list[i].address, list[i].layer, point, wheel);
            }
          return;
        }
    }
}

/* Presses at "from" on the Mac screen and lets go at "to". */
static void GuestDrag(NSPoint from, NSPoint to)
{
  BlueGuestPress(from.x, from.y);
  usleep(100000);
  if (!NSEqualPoints(from, to))
    {
      blueEmu->MouseMove((from.x + to.x) / 2, (from.y + to.y) / 2);
      usleep(60000);
      blueEmu->MouseMove(to.x, to.y);
      usleep(100000);
    }
  blueEmu->MouseButton(0);
}

/* The boxes of the Mac's title bar, which the frame's buttons press.  They
   sit elsewhere before the Appearance Manager's look of Mac OS 8. */
static NSPoint TitleBox(BlueWindow *window, BOOL zoom)
{
  BOOL platinum = BlueGuestRead(0x15a, 2) >= 0x0800;   /* SysVersion */
  CGFloat y = floor((NSMinY(window->outer) + NSMinY(window->part)) / 2);

  if (zoom)
    {
      return NSMakePoint(NSMaxX(window->outer) - (platinum ? 31 : 14), y);
    }
  return NSMakePoint(NSMinX(window->outer) + (platinum ? 10 : 14), y);
}

static void ClickTitleBox(BlueWindow *window, BOOL zoom)
{
  BringToFront(window);
  GuestDrag(TitleBox(window, zoom), TitleBox(window, zoom));
}

/*
 * Makes the Mac do to its window what was done to the Gershwin one, "was" and
 * "is" being its content in host pixels before and after.
 */
static void Follow(BlueWindow *window, NSRect was, NSRect is)
{
  CGFloat scale = BlueScale();
  CGFloat dx = round((NSMinX(is) - NSMinX(was)) / scale);
  CGFloat dy = round((NSMaxY(was) - NSMaxY(is)) / scale);
  CGFloat dw = round((NSWidth(is) - NSWidth(was)) / scale);
  CGFloat dh = round((NSHeight(is) - NSHeight(was)) / scale);

  if (dx == 0 && dy == 0 && (dw == 0 && dh == 0))
    {
      return;
    }
  BringToFront(window);
  if (dx || dy)
    {
      NSPoint title = NSMakePoint(floor(NSMidX(window->outer)),
                                  NSMinY(window->outer) + 4);

      GuestDrag(title, NSMakePoint(title.x + dx, title.y + dy));
      usleep(150000);
    }
  if ((dw || dh) && window->zoomable)
    {
      NSPoint grow = NSMakePoint(NSMaxX(window->part) - 7 + dx,
                                 NSMaxY(window->part) - 7 + dy);

      GuestDrag(grow, NSMakePoint(grow.x + dw, grow.y + dh));
    }
  moved = window->address;
  stale = window->reported;
  settle = [NSDate timeIntervalSinceReferenceDate] + 0.5;
}

static void Scroll(BlueWindow *window, NSPoint point, CGFloat wheel[2])
{
  ScrollLines(window->address, window->layer, point, wheel);
}

/*
 * Under a scale factor a titled window takes the size of its content in
 * points, though its place, like all of a borderless window's frame, is in
 * host pixels.  These turn one kind of content rectangle into the other.
 */
static NSRect TitledContent(NSRect pixels)
{
  pixels.size.width /= BlueHostScale();
  pixels.size.height /= BlueHostScale();
  return pixels;
}

static NSRect PixelContent(NSRect titled)
{
  titled.size.width = round(titled.size.width * BlueHostScale());
  titled.size.height = round(titled.size.height * BlueHostScale());
  return titled;
}

@interface BlueWindowView : NSView
- (NSPoint) guestPointer;
@property (strong) NSBitmapImageRep *rep;
/* The picture from before a title bar was pressed. */
@property (strong) NSBitmapImageRep *before;
@end

@implementation BlueWindowView
{
  NSPoint grabbed;          /* the pointer when a title bar was pressed */
  NSPoint origin;           /* where the window was then */
  BOOL onTitle;
  CGFloat wheel[2];         /* what the wheel has turned, not yet scrolled */
}

BLUE_FILES_DROP_METHODS

- (BOOL) acceptsFirstMouse: (NSEvent *)event
{
  return YES;
}

- (BOOL) acceptsFirstResponder
{
  return YES;
}

- (void) drawRect: (NSRect)rect
{
  BlueWindow *window = (BlueWindow *)[self window];
  NSRect where = [self bounds];

  [[NSColor clearColor] set];
  NSRectFill(rect);
  /* A frame the window manager keeps smaller than the content, above the
     Dock say, shows its top left part rather than all of it squeezed. */
  if (window->framed && _rep != nil)
    {
      CGFloat wide = [_rep pixelsWide] / BlueHostScale();
      CGFloat high = [_rep pixelsHigh] / BlueHostScale();

      where = NSMakeRect(0, NSHeight(where) - high, wide, high);
    }
  [_rep drawInRect: where];
}

/*
 * Where on the Mac screen the pointer is.  A framed window need not be where
 * the Mac has it, as the window manager keeps it clear of the menu bar and the
 * Dock, so there the place in the window is what counts.
 */
- (NSPoint) guestPointer
{
  BlueWindow *window = (BlueWindow *)[self window];

  if (!window->framed)
    {
      return BlueGuestPointer();
    }
  NSPoint p = [self convertPoint: [window mouseLocationOutsideOfEventStream]
                        fromView: nil];

  CGFloat points = BlueHostScale() / BlueScale();

  return NSMakePoint(NSMinX(window->part) + floor(p.x * points),
                     NSMinY(window->part)
                       + floor((NSHeight([self bounds]) - p.y) * points));
}

- (void) mouseDown: (NSEvent *)event
{
  BlueWindow *window = (BlueWindow *)[self window];
  NSPoint p = [self guestPointer];

  [NSApp activateIgnoringOtherApps: YES];
  [window makeKeyAndOrderFront: nil];
  /* Another Mac window may cover this spot, so wait for the Mac. */
  BringToFront(window);
  window->dragged = YES;
  grabbed = [NSEvent mouseLocation];
  origin = [window frame].origin;
  onTitle = !window->framed && p.y < window->contentTop;
  if (onTitle)
    {
      for (NSWindow *other in [NSApp windows])
        {
          if ([other isKindOfClass: [BlueWindow class]])
            {
              BlueWindowView *view = [other contentView];

              [view setBefore: [view rep]];
            }
        }
    }
  BlueGuestPress(p.x, p.y);
}

- (void) mouseDragged: (NSEvent *)event
{
  NSPoint p = [self guestPointer];

  blueEmu->MouseMove(p.x, p.y);
  /* The Mac drags an outline and moves the window on release; move ours
     along meanwhile. */
  if (onTitle)
    {
      NSPoint now = [NSEvent mouseLocation];

      /* The outline is drawn across the Mac's screen, so it would show in the
         windows' pictures: keep those from before it until the move is done. */
      if (!moving && !NSEqualPoints(now, grabbed))
        {
          moving = YES;
          settle = 0;
          for (NSWindow *other in [NSApp windows])
            {
              if ([other isKindOfClass: [BlueWindow class]])
                {
                  BlueWindowView *view = [other contentView];

                  [view setRep: [view before]];
                  [view setNeedsDisplay: YES];
                }
            }
        }

      [[self window] setFrameOrigin: NSMakePoint(origin.x + now.x - grabbed.x,
                                                 origin.y + now.y - grabbed.y)];
    }
}

/* A secondary click is a Control-click, which opens contextual menus. */
- (void) rightMouseDown: (NSEvent *)event
{
  blueEmu->Key(0x36, 1);
  [self mouseDown: event];
}

- (void) rightMouseDragged: (NSEvent *)event
{
  [self mouseDragged: event];
}

- (void) rightMouseUp: (NSEvent *)event
{
  [self mouseUp: event];
  blueEmu->Key(0x36, 0);
}

- (void) scrollWheel: (NSEvent *)event
{
  BlueWindow *window = (BlueWindow *)[self window];

  wheel[0] += [event deltaY];
  wheel[1] += [event deltaX];
  if (!window->floating)
    {
      Scroll(window, [self guestPointer], wheel);
    }
}

- (void) mouseUp: (NSEvent *)event
{
  NSPoint p = [self guestPointer];

  blueEmu->MouseMove(p.x, p.y);
  blueEmu->MouseButton(0);
  BlueWindow *window = (BlueWindow *)[self window];

  window->dragged = NO;
  if (moving)
    {
      moving = NO;
      /* The Mac takes a moment; until then it reports the old place. */
      if (!NSEqualPoints([window frame].origin, origin))
        {
          moved = window->address;
          stale = window->reported;
          settle = [NSDate timeIntervalSinceReferenceDate] + 0.5;
        }
    }
  clicked = [NSDate timeIntervalSinceReferenceDate];
}
@end

@implementation BlueWindows
{
  NSMutableDictionary *windows;     /* by guest address */
  NSArray *order;                   /* guest addresses, front to back */
  NSTimer *timer;
  uint32_t serial;
  Window active;                    /* as last seen */
  BOOL activeOurs;                  /* and whether it was one of these */
  NSString *wanted;                 /* a program to raise, once in front */
  NSTimeInterval wantedAt, raised;
  /* What the Mac is to be asked once its windows are no longer locked. */
  NSMutableArray *asks;
  NSTimeInterval mapped;            /* when a framed window was last made */
}

- (void) start
{
  if (dpy == NULL)
    {
      dpy = XOpenDisplay(NULL);
    }
  windows = [[NSMutableDictionary alloc] init];
  asks = [[NSMutableArray alloc] init];
  order = @[];
  [[NSNotificationCenter defaultCenter] addObserver: self
    selector: @selector(activated:)
        name: NSApplicationDidBecomeActiveNotification object: nil];
  timer = [NSTimer scheduledTimerWithTimeInterval: 1.0 / 30 target: self
    selector: @selector(windowsTick:) userInfo: nil repeats: YES];
  /* Also while the button is down, to follow what is being dragged. */
  [[NSRunLoop currentRunLoop] addTimer: timer forMode: NSEventTrackingRunLoopMode];
}

/* Its Dock icon: its windows all come to the front.  One window clicked, or
   picked in the overview or with Alt-Tab, comes alone. */
- (void) activated: (NSNotification *)n
{
  [self followActive];
  /* Only one program's windows are wanted, or the desktop has raised the
     window itself. */
  if (wanted != nil
      || [NSDate timeIntervalSinceReferenceDate] - raised < 1
      || [self windowFor: ActiveWindow()] != nil)
    {
      return;
    }
  if (OpenPanel() == nil && [order count] > 0)
    {
      [self restack: order raise: YES all: YES];
    }
}

- (BlueWindow *) windowFor: (Window)w
{
  for (BlueWindow *window in [windows allValues])
    {
      if ((Window)(uintptr_t)[window windowRef] == w)
        {
          return window;
        }
    }
  return nil;
}

/*
 * The desktop can activate a window that is not the Mac's front one: tell the
 * Mac.  Only a change counts, so that the Mac can still bring another window
 * forward by itself.
 */
- (void) followActive
{
  Window now = ActiveWindow();

  if (now == active)
    {
      return;
    }
  BlueWindow *picked = [self windowFor: now];
  BOOL closed = activeOurs && [self windowFor: active] == nil;

  active = now;
  activeOurs = picked != nil;
  /* When one of ours has closed, which comes next is the Mac's choice. */
  /* Nor when the window manager has focused a frame it has just put up:
     that is nobody's pick, and could put a window over the Mac's dialog. */
  if (!closed && wanted == nil && picked != nil && !picked->floating
      && !(picked->framed
           && [NSDate timeIntervalSinceReferenceDate] - picked->made < 1)
      && !IsInFront(picked->address))
    {
      blueEmu->SelectWindow(picked->address, picked->layer);
    }
}

- (void) raiseProgram: (NSString *)name
{
  wanted = [name copy];
  wantedAt = [NSDate timeIntervalSinceReferenceDate];
}

/* Asks the window manager for something, as a pager does. */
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

/* The front program's windows, which share its layer with the highlighted
   one, above every other window.  A program may have none. */
- (void) raiseFront
{
  BlueEmuWindow list[MAX_WINDOWS];
  NSMutableArray *its = [NSMutableArray array];
  uint32_t layer = 0;

  blueEmu->Lock();
  int n = blueEmu->Windows(list, MAX_WINDOWS);
  blueEmu->Unlock();
  for (int i = 0; i < n && layer == 0; i++)
    {
      if (list[i].hilited && !list[i].floating)
        {
          layer = list[i].layer;
        }
    }
  for (int i = 0; i < n; i++)
    {
      if (layer != 0 && list[i].layer == layer)
        {
          [its addObject: @(list[i].address)];
        }
    }
  raised = [NSDate timeIntervalSinceReferenceDate];
  if ([its count] > 0)
    {
      [self restack: its raise: YES all: YES];
    }
  else
    {
      [NSApp activateIgnoringOtherApps: YES];
    }
  /* GNUstep may still think itself active, and then says nothing, while the
     Dock's click has made the stand-in the frontmost application: the menu
     bar would stay the stand-in's. */
  Ask("_ACTIVATE_APPLICATION", DefaultRootWindow(dpy), getpid(), 0);
  /* And the keys its program's. */
  for (int i = 0; i < n; i++)
    {
      BlueWindow *front = [windows objectForKey: @(list[i].address)];

      if (list[i].hilited && !list[i].floating && front != nil)
        {
          Ask("_NET_ACTIVE_WINDOW",
              (Window)(uintptr_t)[front windowRef], 2, CurrentTime);
          break;
        }
    }
}

- (void) setHidden: (BOOL)hide
{
  if (hide == _hidden)
    {
      return;
    }
  _hidden = hide;
  if (hide)
    {
      for (BlueWindow *window in [windows allValues])
        {
          [window close];
        }
      [windows removeAllObjects];
      count = 0;
      BluePointerStop();
    }
  order = @[];
  serial = 0;
  moving = NO;
  settle = 0;
}

- (void) stop
{
  [[NSNotificationCenter defaultCenter] removeObserver: self];
  [timer invalidate];
  for (BlueWindow *window in [windows allValues])
    {
      [window close];
    }
  [windows removeAllObjects];
  count = 0;
  BluePointerStop();
}

/*
 * A borderless window shows the Mac window whole; one with a Gershwin frame,
 * its content.  Like the Mac's, it can be resized if it can be zoomed: the
 * Mac's record does not say which windows can.
 */
- (BlueWindow *) newWindow: (NSRect)frame framed: (BOOL)framed
                  zoomable: (BOOL)zoomable
{
  NSUInteger style = !framed ? NSBorderlessWindowMask
    : NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask
      | (zoomable ? NSResizableWindowMask : 0);
  if (framed)
    {
      frame = TitledContent(frame);
    }
  BlueWindow *window = [[BlueWindow alloc] initWithContentRect: frame
    styleMask: style
      backing: NSBackingStoreBuffered defer: NO];
  BlueWindowView *view = [[BlueWindowView alloc]
    initWithFrame: NSMakeRect(0, 0, NSWidth(frame), NSHeight(frame))];

  window->framed = framed;
  window->made = [NSDate timeIntervalSinceReferenceDate];
  window->zoomable = zoomable;
  if (framed)
    {
      __weak BlueWindow *asked = window;

      [window setCloseAsked: ^{
        BlueWindow *w = asked;

        if (w)
          {
            w->closing = [NSDate timeIntervalSinceReferenceDate];
            ClickTitleBox(w, NO);
          }
      }];
      [view setAutoresizingMask: NSViewWidthSizable | NSViewHeightSizable];
    }
  [window setReleasedWhenClosed: NO];
  [window setOpaque: NO];
  [window setBackgroundColor: [NSColor clearColor]];
  [window setContentView: view];
  [window makeFirstResponder: view];
  [view registerForDraggedTypes: BlueFilesDragTypes()];
  /* Else the window manager raises them all over every application's windows
     whenever Blue has the focus, and over Blue's own panels on a click. */
  BlueStandApart(window);
  return window;
}

/* Where on the guest screen the pointer is, when it is over one of these
   windows with no button down; else (-1, -1). */
- (NSPoint) hovered
{
  Window root, child = None;
  int rx, ry, x, y;
  unsigned mask = 0;

  XQueryPointer(dpy, DefaultRootWindow(dpy), &root, &child, &rx, &ry, &x, &y,
                &mask);
  if (child != None && !(mask & (Button1Mask | Button3Mask)))
    {
      for (BlueWindow *window in [windows allValues])
        {
          if (TopLevel((Window)(uintptr_t)[window windowRef]) == child)
            {
              BlueWindowView *view = [window contentView];

              return [view guestPointer];
            }
        }
    }
  return NSMakePoint(-1, -1);
}

- (void) windowsTick: (NSTimer *)tick
{
  BlueEmuWindow list[MAX_WINDOWS];
  NSMutableArray *now = [NSMutableArray array];
  BOOL added = NO;
  BOOL native = [[NSUserDefaults standardUserDefaults]
                  boolForKey: BlueNativeFramesDefault];

  if (_hidden)
    {
      wanted = nil;
      return;
    }
  [self followActive];
  BluePointerTick([self hovered]);
  if (wanted != nil)
    {
      NSTimeInterval waited = [NSDate timeIntervalSinceReferenceDate] - wantedAt;

      if (waited > 2
          || (waited > 0.2
              && [BlueGuestFrontName(BlueGuestReadMenus()) isEqual: wanted]))
        {
          [self raiseFront];
          wanted = nil;
        }
    }
  /* Also with a guest that draws nothing for now. */
  if (mapped && [NSDate timeIntervalSinceReferenceDate] - mapped > 0.6)
    {
      mapped = 0;
      NSWindow *panel = OpenPanel();

      if (panel == nil)
        {
          [self restack: order raise: YES all: NO];
        }
      else
        {
          /* Preferences just turned the frames on, and the window manager
             has focused one of them: without the focus back, Gershwin's bar
             shows no menus. */
          [NSApp activateIgnoringOtherApps: YES];
          [panel makeKeyAndOrderFront: nil];
        }
    }
  if (blueEmu->Serial() == serial)
    {
      return;
    }
  blueEmu->Lock();
  serial = blueEmu->Serial();
  int n = blueEmu->Windows(list, MAX_WINDOWS);

  if (settle)
    {
      for (int i = 0; i < n; i++)
        {
          if (list[i].address == moved
              && !NSEqualRects(BlueHostFrame(NSMakeRect(list[i].x, list[i].y,
                                                        list[i].w, list[i].h)),
                               stale))
            {
              settle = 0;
            }
        }
      if ([NSDate timeIntervalSinceReferenceDate] > settle)
        {
          settle = 0;
        }
    }

  for (int i = 0; i < n; i++)
    {
      int w, h;
      uint32_t version;
      const uint32_t *pixels = blueEmu->WindowPixels(list[i].address, &w, &h,
                                                   &version);

      if (pixels == NULL)
        {
          continue;
        }
      int density = BlueGuestDensity(), stride = w;

      w /= density;
      h /= density;
      NSNumber *key = @(list[i].address);
      NSRect frame = BlueHostFrame(NSMakeRect(list[i].x, list[i].y, w, h));
      BlueWindow *window = [windows objectForKey: key];
      /* A window with a close box is framed; dialogs, palettes and windows
         of other shapes keep the Mac's look. */
      NSRect part = NSMakeRect(list[i].x, list[i].y, w, h), content;
      /* Too narrow for a frame's buttons and a title: Calculator, say. */
      BOOL framed = native && !list[i].floating && w >= 128
        && list[i].contentTop - list[i].y >= 12
        && BlueGuestRead(list[i].address + WRGoAway, 1) != 0
        && ReadContent(list[i].address, &content);
      /* The pictures stop at the edges of the Mac screen. */
      if (framed)
        {
          content = NSIntersectionRect(content, part);
          framed = !NSIsEmptyRect(content);
        }
      BOOL zoomable = framed
        && BlueGuestRead(list[i].address + WRZoom, 1) != 0;

      /* A window still here a while after its close button was pressed is
         one the Mac is asking about.  The window manager would offer to force
         quit Blue for that, unless it is given a new window. */
      BOOL refused = window != nil && window->closing
        && [NSDate timeIntervalSinceReferenceDate] - window->closing > 1.5;

      if (window != nil && (refused || window->framed != framed
                            || window->zoomable != zoomable))
        {
          [window close];
          [windows removeObjectForKey: key];
          window = nil;
        }
      BOOL fresh = window == nil;

      if (framed)
        {
          part = content;
        }
      if (fresh)
        {
          window = [self newWindow: framed ? BlueHostFrame(part) : frame
                            framed: framed zoomable: zoomable];
          window->address = list[i].address;
          window->layer = list[i].layer;
          [windows setObject: window forKey: key];
          added = YES;
        }
      window->contentTop = list[i].contentTop;
      /* Palettes float above their documents and are not switched to; nor
         are dialogs without a close box, which belong to what asked. */
      if (!framed && (fresh || window->floating != list[i].floating))
        {
          BOOL dialog = BlueGuestRead(list[i].address + WRKind, 2) == 2
            && BlueGuestRead(list[i].address + WRGoAway, 1) == 0;

          SetListed(window, !list[i].floating && !dialog);
        }
      window->floating = list[i].floating;
      window->hilited = list[i].hilited;
      BlueIdentityWindow(window, list[i].address, list[i].layer);
      window->reported = frame;
      [window setTitle: [NSString stringWithCString: list[i].title
                               encoding: NSMacOSRomanStringEncoding] ?: @""];
      /* The overview and Alt-Tab show it. */
      if ([[window title] length] == 0)
        {
          [window setTitle: @"Untitled"];
        }
      window->outer = NSMakeRect(list[i].x, list[i].y, w, h);
      if (!NSEqualRects(window->part, part))
        {
          window->part = part;
          window->version = version - 1;
        }
      if (framed)
        {
          [self place: window];
        }
      else if (!window->dragged && !(settle && window->address == moved)
               && !NSEqualRects([window frame], frame))
        {
          [window setFrame: frame display: NO];
          window->version = version - 1;
        }
      BlueWindowView *view = [window contentView];

      if (window->version != version
          && (!(moving || settle) || [view rep] == nil))
        {
          window->version = version;
          [view setRep: BlueGuestImagePart(
            pixels + (int)(NSMinY(part) - list[i].y) * density * stride
              + (int)(NSMinX(part) - list[i].x) * density,
            stride, NSWidth(part), NSHeight(part), NSMinX(part), NSMinY(part))];
          [view setNeedsDisplay: YES];
        }
      [now addObject: key];
    }
  blueEmu->Unlock();
  /* These take a moment, so the timer may come round meanwhile. */
  NSArray *asked = [asks copy];

  [asks removeAllObjects];
  for (void (^ask)(void) in asked)
    {
      ask();
    }

  for (NSNumber *key in [windows allKeys])
    {
      if (![now containsObject: key])
        {
          [[windows objectForKey: key] close];
          [windows removeObjectForKey: key];
        }
    }
  count = [now count];
  /* The window manager maps a framed window in its own time, over those
     raised since: put the Mac's order back once it has. */
  if (added && native)
    {
      mapped = [NSDate timeIntervalSinceReferenceDate];
    }
  if (clicked && [NSDate timeIntervalSinceReferenceDate] - clicked > 0.3)
    {
      clicked = 0;
      order = nil;
    }
  /* "added" also when one was made anew, in the same place in the order. */
  if (added || ![now isEqual: order])
    {
      [self restack: now raise: (added || [NSApp isActive]) && OpenPanel() == nil
                    all: NO];
      order = now;
    }
}

/*
 * Keeps a framed window where the Mac has its content, unless its frame was
 * used to move or resize it: then the Mac window follows.
 */
- (void) place: (BlueWindow *)window
{
  NSTimeInterval time = [NSDate timeIntervalSinceReferenceDate];
  NSRect want = BlueHostFrame(window->part);
  NSRect have = PixelContent([window contentRectForFrameRect: [window frame]]);
  BOOL held = ButtonHeld();

  if (window->adjusting)
    {
      if (!held)
        {
          window->adjusting = NO;
          window->fitted = NO;
          NSRect was = window->seen;

          [asks addObject: ^{ Follow(window, was, have); }];
          /* Back to the Mac's idea of it, once it has had time to act. */
          window->wanted = NSZeroRect;
          window->setAt = 0;
          window->seen = have;
        }
      return;
    }
  if (settle && window->address == moved)
    {
      return;
    }
  if (!NSEqualRects(want, window->wanted))
    {
      if (!held || NSIsEmptyRect(window->wanted))
        {
          window->wanted = want;
          window->setAt = time;
          window->seen = want;
          [window setFrame: [window frameRectForContentRect: TitledContent(want)]
                   display: NO];
        }
    }
  else if (window->setAt && time - window->setAt < 0.7)
    {
      window->seen = have;
    }
  else if (window->setAt)
    {
      /* Where the window manager put it stands, even if that is not where
         the Mac has it: asking the Mac to follow can go round for ever. */
      window->setAt = 0;
      window->seen = have;
      /* One too big to be shown whole is made to fit, so that its scroll
         bars can be reached.  Once: the Mac may refuse. */
      if (window->zoomable && !window->fitted && window->hilited
          && (NSWidth(have) < NSWidth(want) || NSHeight(have) < NSHeight(want)))
        {
          NSRect room = NSMakeRect(NSMinX(want), NSMaxY(want) - NSHeight(have),
                                   NSWidth(have), NSHeight(have));

          window->fitted = YES;
          [asks addObject: ^{ Follow(window, want, room); }];
        }
    }
  else if (!NSEqualRects(have, window->seen))
    {
      if (held)
        {
          window->adjusting = YES;
        }
      else if (window->zoomable && !NSEqualSizes(have.size, window->seen.size))
        {
          /* The frame's zoom button; the Mac has its own idea of the size. */
          window->fitted = NO;
          [asks addObject: ^{ ClickTitleBox(window, YES); }];
          window->seen = have;
          window->wanted = NSZeroRect;
        }
    }
}

/*
 * How many of "now", counted from the back, the screen already has in that
 * order; only those in front of them need raising, and the rest keep their
 * place among other applications' windows.
 */
- (NSUInteger) inOrder: (NSArray *)now below: (Window)dock
{
  Window root, parent, *children = NULL;
  unsigned n = 0, next = 0;
  NSUInteger kept = 0;

  if (!XQueryTree(dpy, DefaultRootWindow(dpy), &root, &parent, &children, &n))
    {
      return 0;
    }
  for (NSNumber *address in [now reverseObjectEnumerator])
    {
      BlueWindow *window = [windows objectForKey: address];
      Window w = window ? TopLevel((Window)(uintptr_t)[window windowRef]) : None;

      if ([window isMiniaturized])
        {
          kept++;
          continue;
        }
      if (w == None || ![window isVisible])
        {
          break;
        }
      /* Bottom first; one that has got above the Dock is out of place. */
      while (next < n && children[next] != w && children[next] != dock)
        {
          next++;
        }
      if (next == n || children[next] != w)
        {
          break;
        }
      kept++;
    }
  if (children)
    {
      XFree(children);
    }
  return kept;
}

/* "now" is front to back.  Unless raising, only new windows are put on screen,
   so that Gershwin's windows keep their place; raising "all" brings every one
   in front of them. */
- (void) restack: (NSArray *)now raise: (BOOL)raise all: (BOOL)all
{
  BlueWindow *key = nil;

  if (raise)
    {
      [NSApp activateIgnoringOtherApps: YES];
    }
  /* Back to front, each on top of the one before.  The server is asked
     directly: GNUstep leaves a window that is already on screen where it is. */
  Window dock = LowestDock(dpy);
  NSUInteger kept = all ? 0 : [self inOrder: now below: dock];
  NSUInteger behind = 0;

  for (NSNumber *address in [now reverseObjectEnumerator])
    {
      BOOL stays = behind++ < kept;

      BlueWindow *window = [windows objectForKey: address];

      /* Activating may call back here with the order from before, which can
         name windows that have since closed. */
      /* One in the Dock stays there, until the Dock icon asks for all. */
      if (window == nil || (!all && [window isMiniaturized]))
        {
          continue;
        }
      if ((raise && !stays) || ![window isVisible])
        {
          [window orderFront: nil];
          RaiseBelowDock(dpy, TopLevel((Window)(uintptr_t)[window windowRef]),
                         dock);
        }
      if (!window->floating && IsInFront([address unsignedIntValue]))
        {
          key = window;
        }
    }
  XFlush(dpy);
  if (raise)
    {
      [key makeKeyWindow];
    }
}
@end

/* Without a process ID the window manager leaves a window alone. */
void BlueStandApart(NSWindow *window)
{
  Display *dpy = XOpenDisplay(NULL);

  if (dpy == NULL)
    {
      return;
    }
  XDeleteProperty(dpy, (Window)(uintptr_t)[window windowRef],
                  XInternAtom(dpy, "_NET_WM_PID", False));
  XCloseDisplay(dpy);
}
