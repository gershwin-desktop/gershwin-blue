/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A window record, or the layer that all of a program's windows share, lies
 * in that program's partition: that names the program of each window.  Each window then gets
 * the program's icon (_NET_WM_ICON) and, as WM_CLASS, its name.  It keeps
 * having no process ID (BlueStandApart).
 */

#import "BlueIdentity.h"

#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <X11/Xutil.h>

/* One window on screen. */
@interface BlueIdentityRecord : NSObject
@property (weak) NSWindow *window;
@property uint32_t address, layer;
@property uint64_t program;   /* whose identity it has; 0 for none yet */
@end

@implementation BlueIdentityRecord
@end

static NSMutableDictionary *records;     /* by X window */
static BlueEmuApp *running;
static int runningCount;

NSString *BlueIdentityName(const BlueEmuApp *app)
{
  static NSMutableDictionary *names;
  NSString *guest = [NSString stringWithCString: app->name
                              encoding: NSMacOSRomanStringEncoding];
  NSString *name = [guest stringByReplacingOccurrencesOfString: @"/"
                                                    withString: @":"];

  if ([name length] == 0 || [name hasPrefix: @"."])
    {
      return nil;
    }
  if (names == nil)
    {
      names = [[NSMutableDictionary alloc] init];
    }
  NSString *known = [names objectForKey: name];

  if (known == nil)
    {
      /* The desktop tells applications apart by name. */
      known = [[NSWorkspace sharedWorkspace] fullPathForApplication: name] != nil
        ? [name stringByAppendingString: @" (Blue)"] : name;
      [names setObject: known forKey: name];
    }
  return known;
}

/* Averages "from" down to "size" pixels square, weighing colour by how much
   of it shows. */
static void Shrink(const uint32_t *from, int side, uint32_t *to, int size)
{
  for (int y = 0; y < size; y++)
    {
      for (int x = 0; x < size; x++)
        {
          double a = 0, r = 0, g = 0, b = 0, area = 0;
          double top = (double)y * side / size, bottom = (double)(y + 1) * side / size;
          double left = (double)x * side / size, right = (double)(x + 1) * side / size;

          for (int j = top; j < side && j < bottom; j++)
            {
              for (int i = left; i < side && i < right; i++)
                {
                  double part = (MIN(j + 1, bottom) - MAX(j, top))
                    * (MIN(i + 1, right) - MAX(i, left));
                  uint32_t p = from[j * side + i];
                  double alpha = (p >> 24) * part;

                  area += part;
                  a += alpha;
                  r += (p >> 16 & 255) * alpha;
                  g += (p >> 8 & 255) * alpha;
                  b += (p & 255) * alpha;
                }
            }
          to[y * size + x] = a < 0.5 ? 0
            : (uint32_t)(a / area + 0.5) << 24 | (uint32_t)(r / a + 0.5) << 16
              | (uint32_t)(g / a + 0.5) << 8 | (uint32_t)(b / a + 0.5);
        }
    }
}

NSData *BlueIdentityIcon(const BlueEmuApp *app, int size)
{
  int side = app->iconSize;
  BOOL shows = NO;

  if (side <= 0 || side > BlueEmuIconMax)
    {
      return nil;
    }
  for (int i = 0; i < side * side && !shows; i++)
    {
      shows = app->icon[i] >> 24 != 0;
    }
  if (!shows)
    {
      return nil;
    }
  int times = (size + side - 1) / side, large = side * times;
  NSMutableData *big = [NSMutableData dataWithLength: (NSUInteger)large * large * 4];
  NSMutableData *icon = [NSMutableData dataWithLength: (NSUInteger)size * size * 4];
  uint32_t *to = [big mutableBytes];

  for (int y = 0; y < large; y++)
    {
      for (int x = 0; x < large; x++)
        {
          to[y * large + x] = app->icon[y / times * side + x / times];
        }
    }
  Shrink(to, large, [icon mutableBytes], size);
  return icon;
}

static void Identify(Display *dpy, Window w, const BlueEmuApp *app)
{
  static const int sizes[] = { 32, 48, 128 };
  NSMutableData *property = [NSMutableData data];
  NSString *name = BlueIdentityName(app);

  if (name == nil)
    {
      return;
    }
  for (int s = 0; s < 3; s++)
    {
      NSData *icon = BlueIdentityIcon(app, sizes[s]);
      const uint32_t *pixels = [icon bytes];
      long header[2] = { sizes[s], sizes[s] };

      if (icon == nil)
        {
          break;
        }
      /* Format 32 properties are handed to Xlib as longs. */
      [property appendBytes: header length: sizeof(header)];
      for (int i = 0; i < sizes[s] * sizes[s]; i++)
        {
          long pixel = pixels[i];

          [property appendBytes: &pixel length: sizeof(pixel)];
        }
    }
  if ([property length] > 0)
    {
      XChangeProperty(dpy, w, XInternAtom(dpy, "_NET_WM_ICON", False),
                      XA_CARDINAL, 32, PropModeReplace, [property bytes],
                      [property length] / sizeof(long));
    }
  /* The class is what tells applications apart; the instance stays Blue's,
     so that a Dock which knows Blue's bundle makes no tile of its own. */
  const char *class = [name UTF8String];
  XClassHint hint = { .res_name = (char *)"Blue", .res_class = (char *)class };

  XSetClassHint(dpy, w, &hint);
}

static BOOL Within(uint32_t address, const BlueEmuApp *app)
{
  return address >= app->partition
    && address - app->partition < app->partitionSize;
}

/* Gives every window the identity of its program, as far as that is known. */
static void Apply(void)
{
  static Display *dpy;
  NSMutableDictionary *layers = [NSMutableDictionary dictionary];
  BOOL changed = NO;

  if (dpy == NULL)
    {
      dpy = XOpenDisplay(NULL);
    }
  if (dpy == NULL)
    {
      return;
    }
  for (NSNumber *key in [records allKeys])
    {
      BlueIdentityRecord *record = [records objectForKey: key];

      if ([record window] == nil)
        {
          [records removeObjectForKey: key];
          continue;
        }
      for (int i = 0; i < runningCount; i++)
        {
          /* Some, as the Finder, keep window records elsewhere, but not
             their layer. */
          if (record.layer != 0
              && (Within(record.address, &running[i])
                  || Within(record.layer, &running[i])))
            {
              [layers setObject: @(i) forKey: @(record.layer)];
            }
        }
    }
  for (NSNumber *key in records)
    {
      BlueIdentityRecord *record = [records objectForKey: key];
      NSNumber *i = [layers objectForKey: @(record.layer)];

      if (i == nil || record.program == running[[i intValue]].id)
        {
          continue;
        }
      record.program = running[[i intValue]].id;
      Identify(dpy, [key unsignedLongValue], &running[[i intValue]]);
      changed = YES;
    }
  if (changed)
    {
      XFlush(dpy);
    }
}

void BlueIdentityWindow(NSWindow *window, uint32_t address, uint32_t layer)
{
  NSNumber *key = @((unsigned long)(uintptr_t)[window windowRef]);
  BlueIdentityRecord *record = [records objectForKey: key];

  if (record != nil && [record window] == window && record.address == address
      && record.layer == layer)
    {
      return;
    }
  if (records == nil)
    {
      records = [[NSMutableDictionary alloc] init];
    }
  record = [[BlueIdentityRecord alloc] init];
  record.window = window;
  record.address = address;
  record.layer = layer;
  [records setObject: record forKey: key];
  Apply();
}

void BlueIdentityApps(const BlueEmuApp *apps, int n)
{
  if (running == NULL)
    {
      running = malloc(BlueEmuAppMax * sizeof(BlueEmuApp));
    }
  runningCount = MIN(n, BlueEmuAppMax);
  memcpy(running, apps, runningCount * sizeof(BlueEmuApp));
  Apply();
}
