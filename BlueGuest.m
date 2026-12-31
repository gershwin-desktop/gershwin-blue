/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueGuest.h"
#import "BlueGuestMenus.h"
#import "BlueBackends.h"

#include <math.h>
#include <unistd.h>

NSString * const BlueUseScaleDefault = @"BlueUseScaleFactor";
NSString * const BlueWholeScaleDefault = @"BlueScaleToWholeMultiples";

CGFloat BlueHostScale(void)
{
  static CGFloat scale;

  if (scale == 0)
    {
      scale = [[NSScreen mainScreen] userSpaceScaleFactor];
      if (scale <= 0)
        {
          scale = 1;
        }
    }
  return scale;
}

CGFloat BlueScale(void)
{
  static CGFloat scale;

  if (scale == 0)
    {
      NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

      [defaults registerDefaults: @{ BlueUseScaleDefault: @YES,
                                     BlueWholeScaleDefault: @YES }];
      scale = [defaults boolForKey: BlueUseScaleDefault] ? BlueHostScale() : 1;
      /* The nearest whole one, halves going up: 2 for 1.5. */
      if ([defaults boolForKey: BlueWholeScaleDefault])
        {
          scale = MAX(1, floor(scale + 0.5));
        }
    }
  return scale;
}

int BlueGuestDensity(void)
{
  return blueEmu->Density != NULL ? MAX(1, blueEmu->Density()) : 1;
}

void BlueGuestSize(int *width, int *height)
{
  int w = 0, h = 0, density = 1;

  blueEmu->Lock();
  if (blueEmu->Screen(&w, &h) != NULL)
    {
      density = BlueGuestDensity();
    }
  blueEmu->Unlock();
  *width = w / density;
  *height = h / density;
}

/* Where the left or top edge of a Mac pixel falls among the host's. */
static int Host(CGFloat guest)
{
  return (int)floor(guest * BlueScale() + 0.5);
}

NSRect BlueHostFrame(NSRect r)
{
  int left = Host(NSMinX(r)), top = Host(NSMinY(r));
  int right = Host(NSMaxX(r)), bottom = Host(NSMaxY(r));

  return NSMakeRect(left, NSHeight([[NSScreen mainScreen] frame]) - bottom,
                    right - left, bottom - top);
}

void BlueGuestPress(int x, int y)
{
  blueEmu->MouseMove(x, y);
  /* The Mac has to see where the mouse is before the button goes down. */
  usleep(60000);
  blueEmu->MouseButton(1);
  BlueGuestMenusStale();
}

NSPoint BlueGuestPointer(void)
{
  NSPoint p = [NSEvent mouseLocation];

  return NSMakePoint(floor(p.x / BlueScale()),
                     floor((NSHeight([[NSScreen mainScreen] frame]) - p.y)
                           / BlueScale()));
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

/*
 * What a host pixel shows: Mac pixel "first", or a mix of it and the next one
 * with "weight" (of 256) for the next.  A host pixel is mixed only when the
 * edge between two Mac pixels runs through it, so at whole factors none is.
 */
typedef struct
{
  int first, second, weight;
} Sample;

/* The samples for "count" host pixels from "host" on, along a row or column
   of "size" Mac pixels that begins at Mac coordinate "guest". */
static void Samples(Sample *out, int count, int host, int guest, int size,
                    CGFloat scale)
{
  for (int i = 0; i < count; i++)
    {
      CGFloat from = (host + i) / scale - guest;
      CGFloat to = (host + i + 1) / scale - guest;
      int first = (int)floor(from + 1e-6);
      int second = first + 1;
      CGFloat over = to - second;

      out[i].weight = over > 1e-6 ? (int)(256 * over / (to - from) + 0.5) : 0;
      out[i].first = MAX(0, MIN(first, size - 1));
      out[i].second = MAX(0, MIN(second, size - 1));
    }
}

/* "weight" of 256 of b into a, in each of the four bytes. */
static inline uint32_t Mix(uint32_t a, uint32_t b, int weight)
{
  uint32_t rb = ((a & 0xff00ff) * (256 - weight) + (b & 0xff00ff) * weight) >> 8;
  uint32_t ag = (((a >> 8) & 0xff00ff) * (256 - weight)
                 + ((b >> 8) & 0xff00ff) * weight) >> 8;

  return (rb & 0xff00ff) | ((ag & 0xff00ff) << 8);
}

/* Premultiplied, with a shape that is either there or not. */
static inline uint32_t Shaped(uint32_t pixel)
{
  return pixel >> 24 ? pixel : 0;
}

/* w x h Mac pixels at x, y on the guest screen, from rows of "stride"
   pixels, as "scale" host pixels for each. */
static NSBitmapImageRep *Image(const uint32_t *pixels, int stride, int w, int h,
                               int x, int y, CGFloat scale)
{
  int left = (int)floor(x * scale + 0.5), top = (int)floor(y * scale + 0.5);
  int wide = (int)floor((x + w) * scale + 0.5) - left;
  int high = (int)floor((y + h) * scale + 0.5) - top;
  NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
    initWithBitmapDataPlanes: NULL pixelsWide: wide pixelsHigh: high
               bitsPerSample: 8 samplesPerPixel: 4 hasAlpha: YES isPlanar: NO
              colorSpaceName: NSDeviceRGBColorSpace
                 bytesPerRow: wide * 4 bitsPerPixel: 32];
  uint8_t *dst = [rep bitmapData];
  NSMutableData *samples = [NSMutableData dataWithLength:
    (wide + high) * sizeof(Sample)];
  Sample *across = [samples mutableBytes], *down = across + wide;

  Samples(across, wide, left, x, w, scale);
  Samples(down, high, top, y, h, scale);
  for (int j = 0; j < high; j++)
    {
      const uint32_t *upper = pixels + down[j].first * stride;
      const uint32_t *lower = pixels + down[j].second * stride;

      for (int i = 0; i < wide; i++, dst += 4)
        {
          Sample s = across[i];
          uint32_t pixel = Shaped(upper[s.first]);

          if (s.weight)
            {
              pixel = Mix(pixel, Shaped(upper[s.second]), s.weight);
            }
          if (down[j].weight)
            {
              uint32_t under = Shaped(lower[s.first]);

              if (s.weight)
                {
                  under = Mix(under, Shaped(lower[s.second]), s.weight);
                }
              pixel = Mix(pixel, under, down[j].weight);
            }
          dst[0] = pixel >> 16;
          dst[1] = pixel >> 8;
          dst[2] = pixel;
          dst[3] = pixel >> 24;
        }
    }
  return rep;
}

/* Image() of pictures with BlueGuestDensity() pixels for each of the Mac's. */
static NSBitmapImageRep *Fine(const uint32_t *pixels, int stride, int w, int h,
                              int x, int y, CGFloat scale)
{
  int d = BlueGuestDensity();

  return Image(pixels, stride, w * d, h * d, x * d, y * d, scale / d);
}

NSBitmapImageRep *BlueGuestImage(const uint32_t *pixels, int w, int h,
                                 int x, int y)
{
  return Fine(pixels, w * BlueGuestDensity(), w, h, x, y, BlueScale());
}

NSBitmapImageRep *BlueGuestImagePart(const uint32_t *pixels, int stride,
                                     int w, int h, int x, int y)
{
  return Fine(pixels, stride, w, h, x, y, BlueScale());
}

static NSBitmapImageRep *Crop(NSRect r, CGFloat scale)
{
  NSBitmapImageRep *rep = nil;
  int w, h;

  blueEmu->Lock();
  const uint32_t *screen = blueEmu->Screen(&w, &h);

  if (screen)
    {
      int d = BlueGuestDensity();

      r = NSIntersectionRect(r, NSMakeRect(0, 0, w / d, h / d));
      if (!NSIsEmptyRect(r))
        {
          rep = Fine(screen + (int)NSMinY(r) * d * w + (int)NSMinX(r) * d, w,
                     NSWidth(r), NSHeight(r), NSMinX(r), NSMinY(r), scale);
        }
    }
  blueEmu->Unlock();
  return rep;
}

NSBitmapImageRep *BlueGuestCrop(NSRect r)
{
  return Crop(r, BlueScale());
}

NSBitmapImageRep *BlueGuestScreenImage(void)
{
  return Crop(NSMakeRect(0, 0, CGFLOAT_MAX, CGFLOAT_MAX), 1);
}
