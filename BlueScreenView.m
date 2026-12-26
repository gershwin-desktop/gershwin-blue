/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import "BlueScreenView.h"
#import "BlueFiles.h"
#import "BlueGuest.h"
#import "BlueKeyboard.h"
#import "Emulator/BlueEmu.h"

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
      image = BlueGuestCrop(NSMakeRect(0, 0, CGFLOAT_MAX, CGFLOAT_MAX));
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

  BlueEmuMouseMove(p.x, p.y);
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
  BlueEmuMouseButton(0);
}
@end
