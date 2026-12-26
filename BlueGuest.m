/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import "BlueGuest.h"
#import "BlueBackends.h"

#include <unistd.h>

void BlueGuestPress(int x, int y)
{
  blueEmu->MouseMove(x, y);
  /* The Mac has to see where the mouse is before the button goes down. */
  usleep(60000);
  blueEmu->MouseButton(1);
}

NSPoint BlueGuestPointer(void)
{
  NSPoint p = [NSEvent mouseLocation];

  return NSMakePoint(p.x, NSHeight([[NSScreen mainScreen] frame]) - p.y);
}

NSData *BlueGuestPeek(uint32_t address, unsigned length)
{
  NSMutableData *data = [NSMutableData dataWithLength: length];

  if (!blueEmu->Peek(address, [data mutableBytes], length))
    {
      return nil;
    }
  return data;
}

uint32_t BlueGuestRead(uint32_t address, unsigned length)
{
  uint8_t p[4];
  uint32_t v = 0;

  if (length > 4 || !blueEmu->Peek(address, p, length))
    {
      return 0;
    }
  for (unsigned i = 0; i < length; i++)
    {
      v = (v << 8) | p[i];
    }
  return v;
}

/* Rows of "stride" pixels, w of which are wanted. */
static NSBitmapImageRep *Image(const uint32_t *pixels, int stride, int w, int h)
{
  NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
    initWithBitmapDataPlanes: NULL pixelsWide: w pixelsHigh: h
               bitsPerSample: 8 samplesPerPixel: 4 hasAlpha: YES isPlanar: NO
              colorSpaceName: NSDeviceRGBColorSpace
                 bytesPerRow: w * 4 bitsPerPixel: 32];
  uint8_t *dst = [rep bitmapData];

  for (int y = 0; y < h; y++)
    {
      for (int x = 0; x < w; x++, dst += 4)
        {
          uint32_t pixel = pixels[y * stride + x];
          uint8_t a = pixel >> 24;

          /* Premultiplied, with a shape that is either there or not. */
          dst[0] = a ? pixel >> 16 : 0;
          dst[1] = a ? pixel >> 8 : 0;
          dst[2] = a ? pixel : 0;
          dst[3] = a;
        }
    }
  return rep;
}

NSBitmapImageRep *BlueGuestImage(const uint32_t *pixels, int w, int h)
{
  return Image(pixels, w, w, h);
}

NSBitmapImageRep *BlueGuestCrop(NSRect r)
{
  NSBitmapImageRep *rep = nil;
  int w, h;

  blueEmu->Lock();
  const uint32_t *screen = blueEmu->Screen(&w, &h);

  if (screen)
    {
      r = NSIntersectionRect(r, NSMakeRect(0, 0, w, h));
      if (!NSIsEmptyRect(r))
        {
          rep = Image(screen + (int)NSMinY(r) * w + (int)NSMinX(r), w,
                      NSWidth(r), NSHeight(r));
        }
    }
  blueEmu->Unlock();
  return rep;
}
