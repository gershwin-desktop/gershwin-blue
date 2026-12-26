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
static BOOL PanelOpen(void)
{
  for (NSWindow *w in [NSApp windows])
    {
      if ([w isVisible] && [w level] == NSFloatingWindowLevel)
        {
          return YES;
        }
    }
  return NO;
}

@interface BlueWindow : NSWindow
{
@public
  uint32_t address, layer, version;
  int contentTop;
  BOOL floating;
  BOOL dragged;    /* the button is down in it, so it stays where it is put */
  NSRect reported; /* where the Mac last said it is */
}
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

@interface BlueWindowView : NSView
@property (strong) NSBitmapImageRep *rep;
/* The picture from before a title bar was pressed. */
@property (strong) NSBitmapImageRep *before;
@end

@implementation BlueWindowView
{
  NSPoint grabbed;          /* the pointer when a title bar was pressed */
  NSPoint origin;           /* where the window was then */
  BOOL onTitle;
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
  [[NSColor clearColor] set];
  NSRectFill(rect);
  [_rep drawInRect: [self bounds]];
}

- (void) mouseDown: (NSEvent *)event
{
  BlueWindow *window = (BlueWindow *)[self window];
  NSPoint p = BlueGuestPointer();

  [NSApp activateIgnoringOtherApps: YES];
  [window makeKeyAndOrderFront: nil];
  if (!IsInFront(window->address))
    {
      /* Another Mac window may cover this spot, so wait for the Mac. */
      blueEmu->SelectWindow(window->address, window->layer);
      for (int i = 0; i < 20 && !IsInFront(window->address); i++)
        {
          usleep(30000);
        }
    }
  window->dragged = YES;
  grabbed = [NSEvent mouseLocation];
  origin = [window frame].origin;
  onTitle = p.y < window->contentTop;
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
  NSPoint p = BlueGuestPointer();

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

- (void) mouseUp: (NSEvent *)event
{
  NSPoint p = BlueGuestPointer();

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
  NSTimeInterval asked, raised;
}

- (void) start
{
  if (dpy == NULL)
    {
      dpy = XOpenDisplay(NULL);
    }
  windows = [[NSMutableDictionary alloc] init];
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
  if (!PanelOpen() && [order count] > 0)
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
  if (!closed && wanted == nil && picked != nil && !picked->floating
      && !IsInFront(picked->address))
    {
      blueEmu->SelectWindow(picked->address, picked->layer);
    }
}

- (void) raiseProgram: (NSString *)name
{
  wanted = [name copy];
  asked = [NSDate timeIntervalSinceReferenceDate];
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
}

- (BlueWindow *) newWindow: (NSRect)frame
{
  BlueWindow *window = [[BlueWindow alloc] initWithContentRect: frame
    styleMask: NSBorderlessWindowMask
      backing: NSBackingStoreBuffered defer: NO];
  BlueWindowView *view = [[BlueWindowView alloc]
    initWithFrame: NSMakeRect(0, 0, NSWidth(frame), NSHeight(frame))];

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

- (void) windowsTick: (NSTimer *)tick
{
  BlueEmuWindow list[MAX_WINDOWS];
  NSMutableArray *now = [NSMutableArray array];
  BOOL added = NO;

  [self followActive];
  if (wanted != nil)
    {
      NSTimeInterval waited = [NSDate timeIntervalSinceReferenceDate] - asked;

      if (waited > 2
          || (waited > 0.2
              && [BlueGuestFrontName(BlueGuestReadMenus()) isEqual: wanted]))
        {
          [self raiseFront];
          wanted = nil;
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
      NSNumber *key = @(list[i].address);
      NSRect frame = BlueHostFrame(NSMakeRect(list[i].x, list[i].y, w, h));
      BlueWindow *window = [windows objectForKey: key];
      BOOL fresh = window == nil;

      if (fresh)
        {
          window = [self newWindow: frame];
          window->address = list[i].address;
          window->layer = list[i].layer;
          [windows setObject: window forKey: key];
          added = YES;
        }
      window->contentTop = list[i].contentTop;
      /* Palettes float above their documents and are not switched to. */
      if (fresh || window->floating != list[i].floating)
        {
          SetListed(window, !list[i].floating);
        }
      window->floating = list[i].floating;
      window->reported = frame;
      [window setTitle: [NSString stringWithCString: list[i].title
                               encoding: NSMacOSRomanStringEncoding] ?: @""];
      /* The overview and Alt-Tab show it. */
      if ([[window title] length] == 0)
        {
          [window setTitle: @"Untitled"];
        }
      if (!window->dragged && !(settle && window->address == moved)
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
          [view setRep: BlueGuestImage(pixels, w, h, list[i].x, list[i].y)];
          [view setNeedsDisplay: YES];
        }
      [now addObject: key];
    }
  blueEmu->Unlock();

  for (NSNumber *key in [windows allKeys])
    {
      if (![now containsObject: key])
        {
          [[windows objectForKey: key] close];
          [windows removeObjectForKey: key];
        }
    }
  count = [now count];
  if (clicked && [NSDate timeIntervalSinceReferenceDate] - clicked > 0.3)
    {
      clicked = 0;
      order = nil;
    }
  if (![now isEqual: order])
    {
      [self restack: now raise: (added || [NSApp isActive]) && !PanelOpen()
                    all: NO];
      order = now;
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
      Window w = window ? (Window)(uintptr_t)[window windowRef] : None;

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
      if (window == nil)
        {
          continue;
        }
      if ((raise && !stays) || ![window isVisible])
        {
          [window orderFront: nil];
          RaiseBelowDock(dpy, (Window)(uintptr_t)[window windowRef], dock);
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
