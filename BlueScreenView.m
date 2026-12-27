/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueScreenView.h"
#import "BlueFiles.h"
#import "BlueGuest.h"
#import "BlueKeyboard.h"
#import "BlueBackends.h"
#import "BluePointer.h"
#import "BlueWindows.h"

#include <X11/Xlib.h>

@implementation BlueScreenView
{
  NSBitmapImageRep *image;
  NSTimer *timer;
  uint32_t serial;
  CGFloat wheel[2];
}

- (void) start
{
  [timer invalidate];
  [self registerForDraggedTypes: BlueFilesDragTypes()];
  timer = [NSTimer scheduledTimerWithTimeInterval: 1.0 / 30 target: self
    selector: @selector(screenTick:) userInfo: nil repeats: YES];
}

BLUE_FILES_DROP_METHODS

- (BOOL) acceptsFirstResponder
{
  return YES;
}

- (void) keyDown: (NSEvent *)event
{
  BlueKeyboardEvent(event);
}

- (void) keyUp: (NSEvent *)event
{
  BlueKeyboardEvent(event);
}

- (void) flagsChanged: (NSEvent *)event
{
  BlueKeyboardEvent(event);
}

- (void) stop
{
  [timer invalidate];
}

- (NSPoint) pointer
{
  static Display *dpy;
  Window w = (Window)(uintptr_t)[[self window] windowRef], root, child;
  int rootX, rootY, x = -1, y = -1, left, top;
  unsigned mask, width, height = 0, border, depth;

  if (dpy == NULL)
    {
      dpy = XOpenDisplay(NULL);
    }
  if (dpy == NULL
      || !XQueryPointer(dpy, w, &root, &child, &rootX, &rootY, &x, &y, &mask)
      || !XGetGeometry(dpy, w, &root, &left, &top, &width, &height, &border,
                       &depth))
    {
      return NSMakePoint(-1, -1);
    }
  CGFloat scale = BlueHostScale();

  return NSMakePoint(x / scale, ((int)height - y) / scale);
}

- (void) screenTick: (NSTimer *)tick
{
  NSWindow *window = [self window];

  if (![window isVisible] || [window isMiniaturized])
    {
      return;
    }
  /* The guest's pointer, while this one is in use. */
  if ([window isKeyWindow])
    {
      BluePointerShape(NSPointInRect([self pointer], [self imageRect]));
    }
  if (blueEmu->Serial() != serial || image == nil)
    {
      serial = blueEmu->Serial();
      image = BlueGuestScreenImage();
      [self setNeedsDisplay: YES];
    }
}

/* As large as fits, keeping its shape, in the middle. */
- (NSRect) imageRect
{
  NSRect b = [self bounds];
  NSSize size = [image size];

  if (size.width <= 0 || size.height <= 0)
    {
      return b;
    }
  CGFloat fit = MIN(NSWidth(b) / size.width, NSHeight(b) / size.height);
  CGFloat w = round(size.width * fit), h = round(size.height * fit);

  return NSMakeRect(floor((NSWidth(b) - w) / 2), floor((NSHeight(b) - h) / 2),
                    w, h);
}

- (void) drawRect: (NSRect)rect
{
  [[NSColor blackColor] set];
  NSRectFill(rect);
  [image drawInRect: [self imageRect]];
}

- (BOOL) acceptsFirstMouse: (NSEvent *)event
{
  return YES;
}

- (NSPoint) guestPoint: (NSEvent *)event
{
  NSPoint p = [self convertPoint: [event locationInWindow] fromView: nil];
  NSRect shown = [self imageRect];
  NSSize screen = image ? [image size] : shown.size;
  CGFloat x = (p.x - NSMinX(shown)) * screen.width / NSWidth(shown);
  CGFloat y = (NSMaxY(shown) - p.y) * screen.height / NSHeight(shown);

  return NSMakePoint(MAX(0, MIN(screen.width - 1, x)),
                     MAX(0, MIN(screen.height - 1, y)));
}

- (void) point: (NSEvent *)event
{
  NSPoint p = [self guestPoint: event];

  blueEmu->MouseMove(p.x, p.y);
}

- (void) mouseMoved: (NSEvent *)event
{
  [self point: event];
}

- (void) mouseDown: (NSEvent *)event
{
  NSPoint p = [self guestPoint: event];

  BlueGuestPress(p.x, p.y);
}

- (void) mouseDragged: (NSEvent *)event
{
  [self point: event];
}

- (void) mouseUp: (NSEvent *)event
{
  [self point: event];
  blueEmu->MouseButton(0);
}

- (void) scrollWheel: (NSEvent *)event
{
  wheel[0] += [event deltaY];
  wheel[1] += [event deltaX];
  BlueScrollAt([self guestPoint: event], wheel);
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
@end
