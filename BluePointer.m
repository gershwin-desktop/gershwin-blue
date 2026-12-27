/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BluePointer.h"
#import "BlueGuest.h"
#import "BlueBackends.h"

#include <X11/Xlib.h>

/* Low memory: the Menu Manager's record of open menus. */
#define MENU_SAVE 0x0b5c
#define SAVE_ENTRY 28
#define LEVELS 5

/* A menu the guest has open, shown where it drew it. */
@interface BluePopupView : NSView
@property (strong) NSBitmapImageRep *rep;
@end

@implementation BluePopupView
- (void) drawRect: (NSRect)rect
{
  [_rep drawInRect: [self bounds]];
}

- (BOOL) acceptsFirstMouse: (NSEvent *)event
{
  return YES;
}

- (void) mouseDown: (NSEvent *)event
{
  NSPoint p = BlueGuestPointer();

  BlueGuestPress(p.x, p.y);
}

- (void) mouseDragged: (NSEvent *)event
{
  NSPoint p = BlueGuestPointer();

  blueEmu->MouseMove(p.x, p.y);
}

- (void) mouseUp: (NSEvent *)event
{
  [self mouseDragged: event];
  blueEmu->MouseButton(0);
}
@end

static NSWindow *popups[LEVELS];

static NSWindow *Popup(void)
{
  NSWindow *w = [[NSWindow alloc] initWithContentRect: NSMakeRect(0, 0, 10, 10)
                                            styleMask: NSBorderlessWindowMask
                                              backing: NSBackingStoreBuffered
                                                defer: NO];
  Display *d = XOpenDisplay(NULL);
  XSetWindowAttributes a = { .override_redirect = True };

  [w setContentView: [[BluePopupView alloc] initWithFrame: NSZeroRect]];
  [w setReleasedWhenClosed: NO];
  [w setLevel: NSScreenSaverWindowLevel];
  if (d != NULL)
    {
      XChangeWindowAttributes(d, (Window)(uintptr_t)[w windowRef],
                              CWOverrideRedirect, &a);
      XCloseDisplay(d);
    }
  return w;
}

/* Shows the open menus, and says how many there are. */
static int ShowMenus(void)
{
  uint32_t handle = BlueGuestRead(MENU_SAVE, 4) & 0x7fffffff;
  uint32_t save = handle ? BlueGuestRead(handle, 4) & 0x7fffffff : 0;
  unsigned open = save ? BlueGuestRead(save, 2) : 0;
  int shown = 0;

  for (unsigned off = SAVE_ENTRY; off <= open && shown < LEVELS; off += SAVE_ENTRY)
    {
      int top = (int16_t)BlueGuestRead(save + off, 2);
      int left = (int16_t)BlueGuestRead(save + off + 2, 2);
      int bottom = (int16_t)BlueGuestRead(save + off + 4, 2);
      int right = (int16_t)BlueGuestRead(save + off + 6, 2);

      if (right <= left || bottom <= top)
        {
          continue;
        }
      /* With the frame and shadow the guest draws around the items. */
      NSRect guest = NSMakeRect(left - 1, top - 1,
                                right - left + 3, bottom - top + 3);
      NSRect frame = BlueHostFrame(guest);

      if (popups[shown] == nil)
        {
          popups[shown] = Popup();
        }
      BluePopupView *view = [popups[shown] contentView];

      [view setRep: BlueGuestCrop(guest)];
      if (!NSEqualRects([popups[shown] frame], frame)
          || ![popups[shown] isVisible])
        {
          [popups[shown] setFrame: frame display: NO];
          [popups[shown] orderFrontRegardless];
        }
      [view setNeedsDisplay: YES];
      shown++;
    }
  for (int i = shown; i < LEVELS; i++)
    {
      [popups[i] orderOut: nil];
    }
  return shown;
}

/* The guest's pointer as a host one. */
static NSCursor *GuestCursor(const BlueEmuCursor *c)
{
  int scale = MAX(1, (int)BlueScale());
  NSSize size = NSMakeSize(c->w * scale, c->h * scale);
  NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
    initWithBitmapDataPlanes: NULL pixelsWide: size.width pixelsHigh: size.height
               bitsPerSample: 8 samplesPerPixel: 4 hasAlpha: YES isPlanar: NO
              colorSpaceName: NSDeviceRGBColorSpace
                 bytesPerRow: size.width * 4 bitsPerPixel: 32];
  uint8_t *to = [rep bitmapData];

  for (int y = 0; y < c->h * scale; y++)
    {
      for (int x = 0; x < c->w * scale; x++, to += 4)
        {
          uint32_t pixel = c->argb[(y / scale) * c->w + x / scale];
          BOOL there = pixel >> 24 != 0;

          to[0] = there ? pixel >> 16 : 0;
          to[1] = there ? pixel >> 8 : 0;
          to[2] = there ? pixel : 0;
          to[3] = there ? 255 : 0;
        }
    }
  NSImage *image = [[NSImage alloc] initWithSize: size];

  [image addRepresentation: rep];
  return [[NSCursor alloc] initWithImage: image
                                 hotSpot: NSMakePoint(c->hotX * scale,
                                                      c->hotY * scale)];
}

static void Shape(BOOL over)
{
  static uint32_t serial;
  static NSCursor *cursor;
  static BOOL set;
  static BlueEmuCursor now;

  if (over && blueEmu->CursorImage != NULL && blueEmu->CursorImage(&now)
      && now.serial != serial)
    {
      serial = now.serial;
      cursor = now.w > 0 ? GuestCursor(&now) : nil;
      set = NO;
    }
  if (!over || cursor == nil)
    {
      if (set || [NSCursor currentCursor] == cursor)
        {
          [[NSCursor arrowCursor] set];
          set = NO;
        }
      return;
    }
  if (!set || [NSCursor currentCursor] != cursor)
    {
      [cursor set];
      set = YES;
    }
}

void BluePointerTick(NSPoint over)
{
  static NSPoint last = { -1, -1 };
  static int menus;
  BOOL inside = over.x >= 0;

  menus = ShowMenus();
  if (menus > 0 && !inside)
    {
      over = BlueGuestPointer();
      inside = YES;
    }
  if (inside && !NSEqualPoints(over, last))
    {
      blueEmu->MouseMove(over.x, over.y);
    }
  last = over;
  Shape(inside);
}

void BluePointerShape(BOOL over)
{
  Shape(over);
}

void BluePointerStop(void)
{
  for (int i = 0; i < LEVELS; i++)
    {
      [popups[i] orderOut: nil];
    }
}
