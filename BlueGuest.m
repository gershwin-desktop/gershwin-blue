/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueGuest.h"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

static int sock = -1;

BOOL BlueGuestConnect(int port)
{
  struct sockaddr_in a = { 0 };

  a.sin_family = AF_INET;
  a.sin_port = htons(port);
  a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  sock = socket(AF_INET, SOCK_STREAM, 0);
  if (connect(sock, (struct sockaddr *)&a, sizeof(a)) != 0)
    {
      close(sock);
      sock = -1;
      return NO;
    }
  return YES;
}

BOOL BlueGuestConnected(void)
{
  return sock >= 0;
}

NSString *BlueGuestCommand(NSString *line)
{
  NSData *out = [[line stringByAppendingString: @"\n"]
                  dataUsingEncoding: NSASCIIStringEncoding];
  char reply[4096];
  size_t n = 0;

  if (write(sock, [out bytes], [out length]) != (ssize_t)[out length])
    {
      return @"";
    }
  while (n < sizeof(reply) - 1 && read(sock, reply + n, 1) == 1
         && reply[n] != '\n')
    {
      n++;
    }
  reply[n] = 0;
  return [NSString stringWithUTF8String: reply] ?: @"";
}

void BlueGuestMouse(int x, int y)
{
  BlueGuestCommand([NSString stringWithFormat: @"mouse %d %d", x, y]);
}

void BlueGuestPress(int x, int y)
{
  BlueGuestMouse(x, y);
  /* The Mac has to see where the mouse is before the button goes down. */
  usleep(60000);
  BlueGuestCommand(@"down");
}

NSData *BlueGuestPeek(uint32_t address, unsigned length)
{
  NSMutableData *data = [NSMutableData data];

  while (length > 0)
    {
      unsigned chunk = length > 1024 ? 1024 : length;
      NSString *r = BlueGuestCommand([NSString stringWithFormat:
                                        @"peek 0x%x %u", address, chunk]);
      const char *s;

      if ([r hasPrefix: @"ok "] == NO || [r length] < 3 + chunk * 2)
        {
          return nil;
        }
      s = [r UTF8String] + 3;
      for (unsigned i = 0; i < chunk; i++)
        {
          unsigned byte = 0;

          sscanf(s + i * 2, "%2x", &byte);
          uint8_t b = byte;
          [data appendBytes: &b length: 1];
        }
      address += chunk;
      length -= chunk;
    }
  return data;
}

uint32_t BlueGuestRead(uint32_t address, unsigned length)
{
  NSData *d = BlueGuestPeek(address, length);
  const uint8_t *p = [d bytes];
  uint32_t v = 0;

  for (NSUInteger i = 0; i < [d length]; i++)
    {
      v = (v << 8) | p[i];
    }
  return v;
}

/* The guest screen as written by testctl: a 24-bit bottom-up BMP. */
NSBitmapImageRep *BlueGuestCrop(NSData *bmp, NSRect r)
{
  const uint8_t *p = [bmp bytes];

  if ([bmp length] < 54)
    {
      return nil;
    }
  int off = *(const int32_t *)(p + 10);
  int w = *(const int32_t *)(p + 18);
  int h = *(const int32_t *)(p + 22);
  int rows = abs(h);
  int stride = (w * 3 + 3) & ~3;

  r = NSIntersectionRect(r, NSMakeRect(0, 0, w, rows));
  if (NSIsEmptyRect(r) || [bmp length] < (NSUInteger)(off + stride * rows))
    {
      return nil;
    }
  NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
    initWithBitmapDataPlanes: NULL pixelsWide: NSWidth(r) pixelsHigh: NSHeight(r)
               bitsPerSample: 8 samplesPerPixel: 3 hasAlpha: NO isPlanar: NO
              colorSpaceName: NSDeviceRGBColorSpace
                 bytesPerRow: NSWidth(r) * 3 bitsPerPixel: 24];
  for (int y = 0; y < NSHeight(r); y++)
    {
      int gy = NSMinY(r) + y;
      const uint8_t *src = p + off + stride * (h > 0 ? rows - 1 - gy : gy)
        + (int)NSMinX(r) * 3;
      uint8_t *dst = [rep bitmapData] + y * (int)NSWidth(r) * 3;

      for (int i = 0; i < NSWidth(r); i++, src += 3, dst += 3)
        {
          dst[0] = src[2];
          dst[1] = src[1];
          dst[2] = src[0];
        }
    }
  return rep;
}
