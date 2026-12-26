/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueScreenView.h"
#import "BlueGuest.h"

#define SHOT_PATH [NSTemporaryDirectory() stringByAppendingPathComponent: @"blue-screen.bmp"]

@implementation BlueScreenView
{
  NSBitmapImageRep *image;
  NSTimer *timer;
}

- (void) start
{
  [timer invalidate];
  timer = [NSTimer scheduledTimerWithTimeInterval: 0.25 target: self
    selector: @selector(screenTick:) userInfo: nil repeats: YES];
}

- (void) stop
{
  [timer invalidate];
}

- (void) screenTick: (NSTimer *)tick
{
  if (![[self window] isVisible]
      || ![BlueGuestCommand([@"shot " stringByAppendingString: SHOT_PATH]) hasPrefix: @"ok"])
    {
      return;
    }
  NSData *data = [NSData dataWithContentsOfFile: SHOT_PATH];
  if (data != nil)
    {
      image = BlueGuestCrop(data, NSMakeRect(0, 0, CGFLOAT_MAX, CGFLOAT_MAX));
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

  BlueGuestMouse(p.x, p.y);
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
  BlueGuestCommand(@"up");
}
@end
