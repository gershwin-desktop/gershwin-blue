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

@implementation BlueScreenView
{
  NSBitmapImageRep *image;
  NSTimer *timer;
}

- (void) start
{
  [timer invalidate];
  [self registerForDraggedTypes: BlueFilesDragTypes()];
  timer = [NSTimer scheduledTimerWithTimeInterval: 0.1 target: self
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

- (void) screenTick: (NSTimer *)tick
{
  if ([[self window] isVisible])
    {
      image = BlueGuestScreenImage();
      [self setNeedsDisplay: YES];
    }
}

- (void) drawRect: (NSRect)rect
{
  [[NSColor blackColor] set];
  NSRectFill(rect);
  [image drawInRect: [self bounds]];
}

- (BOOL) acceptsFirstMouse: (NSEvent *)event
{
  return YES;
}

- (NSPoint) guestPoint: (NSEvent *)event
{
  NSPoint p = [self convertPoint: [event locationInWindow] fromView: nil];
  NSSize screen = image ? [image size] : [self bounds].size;

  return NSMakePoint(p.x * screen.width / NSWidth([self bounds]),
                     (NSHeight([self bounds]) - p.y) * screen.height
                       / NSHeight([self bounds]));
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
