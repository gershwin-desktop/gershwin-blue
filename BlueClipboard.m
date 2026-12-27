/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The guest's clipboard holds MacRoman text with a style scrap, and pictures
 * in QuickDraw's format.  Here they become a string, rich text and images, and
 * back again.  The guest's side draws its own pictures (the emulator's
 * clip_blue.cpp), so only writing them is done here.
 */

#import "BlueBackends.h"
#import <AppKit/AppKit.h>

#include <stdlib.h>
#include <string.h>

#import "BlueClipboard.h"

enum
{
  MaxText = 256 * 1024,
  /* The guest keeps its clipboard in the memory of the program in front,
     which may have only a few hundred kilobytes to spare.  A large picture is
     offered in smaller sizes too, down to about this many bytes. */
  SmallPicture = 96 * 1024,
  MaxPixels = 4 * 1000 * 1000,
  MaxSide = 4000,
  /* What a style scrap can name. */
  MaxRuns = 1600
};

enum { Bold = 1, Italic = 2, Underline = 4 };

/* What both sides hold, as far as is known; so that nothing goes back to
   where it came from. */
static NSData *shared;

#pragma mark - Items

static void addItem(NSMutableData *items, const char *type, NSData *data)
{
  uint32_t length = (uint32_t)[data length];

  [items appendBytes: type length: 4];
  [items appendBytes: &length length: 4];
  [items appendData: data];
}

static NSData *item(NSData *items, const char *type)
{
  const uint8_t *p = [items bytes];
  NSUInteger size = [items length], at = 0;

  while (size - at >= 8)
    {
      uint32_t length;

      memcpy(&length, p + at + 4, 4);
      if (length > size - at - 8)
        {
          break;
        }
      if (memcmp(p + at, type, 4) == 0)
        {
          return [items subdataWithRange: NSMakeRange(at + 8, length)];
        }
      at += 8 + length;
    }
  return nil;
}

static void put16(NSMutableData *data, uint32_t value)
{
  uint8_t bytes[2] = { value >> 8, value };

  [data appendBytes: bytes length: 2];
}

static void put32(NSMutableData *data, uint32_t value)
{
  put16(data, value >> 16);
  put16(data, value);
}

static uint32_t get16(const uint8_t *p)
{
  return p[0] << 8 | p[1];
}

#pragma mark - Text

static NSString *fromMacRoman(NSData *data)
{
  NSString *text = [[NSString alloc] initWithData: data
                                         encoding: NSMacOSRomanStringEncoding];

  return [text stringByReplacingOccurrencesOfString: @"\r" withString: @"\n"];
}

static NSData *toMacRoman(NSString *text)
{
  text = [text stringByReplacingOccurrencesOfString: @"\r\n" withString: @"\n"];
  text = [text stringByReplacingOccurrencesOfString: @"\n" withString: @"\r"];
  /* Accents written as separate marks have no MacRoman form. */
  return [[text precomposedStringWithCanonicalMapping]
           dataUsingEncoding: NSMacOSRomanStringEncoding
        allowLossyConversion: YES];
}

/* The nearest font this system has to one of the guest's. */
static NSFont *hostFont(NSString *name, CGFloat size, unsigned face)
{
  NSFontManager *fonts = [NSFontManager sharedFontManager];
  NSArray *installed = [fonts availableFontFamilies];
  NSArray *like;
  NSFont *font = nil;

  if ([name isEqualToString: @"Monaco"] || [name isEqualToString: @"Courier"])
    {
      like = @[ @"Courier", @"Nimbus Mono PS", @"Liberation Mono" ];
    }
  else if ([name isEqualToString: @"Times"]
           || [name isEqualToString: @"New York"])
    {
      like = @[ @"Times", @"Nimbus Roman", @"Liberation Serif" ];
    }
  else if ([name isEqualToString: @"Palatino"])
    {
      like = @[ @"Palatino", @"Palladio", @"Nimbus Roman" ];
    }
  else
    {
      like = @[ @"Helvetica", @"Nimbus Sans", @"Liberation Sans" ];
    }
  for (NSString *family in
         [(name ? @[ name ] : @[]) arrayByAddingObjectsFromArray: like])
    {
      if ([installed containsObject: family])
        {
          font = [fonts fontWithFamily: family
                                traits: ((face & Bold) ? NSBoldFontMask : 0)
                                        | ((face & Italic)
                                           ? NSItalicFontMask : 0)
                                weight: (face & Bold) ? 9 : 5
                                  size: size];
          break;
        }
    }
  return font != nil ? font : [NSFont userFontOfSize: size];
}

/* Styled text from the guest's text, style scrap and font names; nil when the
   styles do not fit. */
static NSAttributedString *styledText(NSData *text, NSData *styl, NSData *names)
{
  const uint8_t *p = [styl bytes], *n = [names bytes];
  NSUInteger length = [text length];
  NSUInteger runs = [styl length] >= 2 ? get16(p) : 0;
  NSMutableDictionary *fonts = [NSMutableDictionary dictionary];
  NSMutableAttributedString *styled = [[NSMutableAttributedString alloc] init];

  if (runs == 0 || [styl length] < 2 + 20 * runs)
    {
      return nil;
    }
  for (NSUInteger at = 0; at + 3 <= [names length]; )
    {
      NSUInteger count = n[at + 2];

      if (at + 3 + count > [names length])
        {
          break;
        }
      fonts[@(get16(n + at))]
        = fromMacRoman([names subdataWithRange: NSMakeRange(at + 3, count)]);
      at += 3 + count;
    }
  for (NSUInteger i = 0; i < runs; i++)
    {
      const uint8_t *run = p + 2 + 20 * i;
      NSUInteger start = (get16(run) << 16) | get16(run + 2);
      NSUInteger end = i + 1 < runs
        ? (get16(run + 20) << 16) | get16(run + 22) : length;
      unsigned face = run[10], size = get16(run + 12);

      if (start >= end || end > length)
        {
          continue;
        }
      NSString *piece = fromMacRoman([text subdataWithRange:
                                        NSMakeRange(start, end - start)]);
      NSMutableDictionary *attributes = [NSMutableDictionary dictionary];

      attributes[NSFontAttributeName]
        = hostFont(fonts[@(get16(run + 8))], size ? size : 12, face);
      if (face & Underline)
        {
          attributes[NSUnderlineStyleAttributeName] = @(NSUnderlineStyleSingle);
        }
      if (get16(run + 14) || get16(run + 16) || get16(run + 18))
        {
          attributes[NSForegroundColorAttributeName]
            = [NSColor colorWithCalibratedRed: get16(run + 14) / 65535.0
                                        green: get16(run + 16) / 65535.0
                                         blue: get16(run + 18) / 65535.0
                                        alpha: 1];
        }
      [styled appendAttributedString:
                [[NSAttributedString alloc] initWithString: piece
                                                attributes: attributes]];
    }
  return [styled length] ? styled : nil;
}

/* The guest's name for a font of this system, or the family's own. */
static NSString *guestFontName(NSFont *font)
{
  NSString *family = [font familyName];
  NSString *lower = [family lowercaseString];

  if (font == nil)
    {
      return @"Geneva";
    }
  if ([font isFixedPitch] || [lower containsString: @"mono"]
      || [lower containsString: @"courier"])
    {
      return @"Courier";
    }
  if ([lower containsString: @"palladio"])
    {
      return @"Palatino";
    }
  if ([lower containsString: @"times"] || [lower containsString: @"roman"]
      || ([lower containsString: @"serif"]
          && ![lower containsString: @"sans"]))
    {
      return @"Times";
    }
  if ([lower containsString: @"sans"] || [lower containsString: @"helvetica"]
      || [lower containsString: @"arial"])
    {
      return @"Helvetica";
    }
  return family;
}

/* The text, style scrap and font names of styled text, added to "items". */
static void addStyledText(NSMutableData *items, NSAttributedString *styled)
{
  NSMutableData *text = [NSMutableData data], *styl = [NSMutableData data];
  NSMutableData *names = [NSMutableData data];
  NSMutableArray *fonts = [NSMutableArray array];
  NSFontManager *manager = [NSFontManager sharedFontManager];
  NSUInteger length = [styled length], runs = 0;

  put16(styl, 0);
  for (NSUInteger at = 0; at < length && [text length] < MaxText; )
    {
      NSRange range;
      NSDictionary *attributes
        = [styled attributesAtIndex: at
              longestEffectiveRange: &range
                            inRange: NSMakeRange(at, length - at)];
      NSData *piece = toMacRoman([[styled string] substringWithRange: range]);
      NSFont *font = attributes[NSFontAttributeName];
      NSColor *colour = [attributes[NSForegroundColorAttributeName]
                          colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
      NSString *name = guestFontName(font);
      CGFloat size = font ? [font pointSize] : 12;
      NSFontTraitMask traits = font ? [manager traitsOfFont: font] : 0;
      unsigned face = ((traits & NSBoldFontMask) ? Bold : 0)
        | ((traits & NSItalicFontMask) ? Italic : 0)
        | ([attributes[NSUnderlineStyleAttributeName] intValue]
           ? Underline : 0);

      at = NSMaxRange(range);
      if ([piece length] == 0 || runs == MaxRuns)
        {
          [text appendData: piece];
          continue;
        }
      if (![fonts containsObject: name])
        {
          NSData *bytes = toMacRoman(name);
          uint8_t count = (uint8_t)MIN([bytes length], (NSUInteger)63);

          put16(names, (uint32_t)[fonts count]);
          [names appendBytes: &count length: 1];
          [names appendData: [bytes subdataWithRange: NSMakeRange(0, count)]];
          [fonts addObject: name];
        }
      put32(styl, (uint32_t)[text length]);
      put16(styl, (uint32_t)(size * 1.25));       /* line height */
      put16(styl, (uint32_t)size);                /* ascent */
      put16(styl, (uint32_t)[fonts indexOfObject: name]);
      put16(styl, face << 8);
      put16(styl, (uint32_t)size);
      put16(styl, (uint32_t)([colour redComponent] * 65535));
      put16(styl, (uint32_t)([colour greenComponent] * 65535));
      put16(styl, (uint32_t)([colour blueComponent] * 65535));
      runs++;
      [text appendData: piece];
    }
  uint8_t *count = [styl mutableBytes];

  count[0] = runs >> 8;
  count[1] = runs;
  if ([text length] > MaxText)
    {
      [text setLength: MaxText];
    }
  if ([text length] == 0)
    {
      return;
    }
  addItem(items, "TEXT", text);
  addItem(items, "styl", styl);
  addItem(items, "Fnam", names);
}

#pragma mark - Pictures

/* The image for the guest's pixels (the 'Pixl' item). */
static NSBitmapImageRep *imageFromPixels(NSData *data)
{
  uint32_t width, height;
  const uint8_t *p = [data bytes];

  if ([data length] < 8)
    {
      return nil;
    }
  memcpy(&width, p, 4);
  memcpy(&height, p + 4, 4);
  if (width == 0 || height == 0
      || (uint64_t)width * height * 4 > [data length] - 8)
    {
      return nil;
    }
  NSBitmapImageRep *image = [[NSBitmapImageRep alloc]
    initWithBitmapDataPlanes: NULL
                  pixelsWide: width
                  pixelsHigh: height
               bitsPerSample: 8
             samplesPerPixel: 3
                    hasAlpha: NO
                    isPlanar: NO
              colorSpaceName: NSCalibratedRGBColorSpace
                 bytesPerRow: width * 3
                bitsPerPixel: 24];
  uint8_t *out = [image bitmapData];

  p += 8;
  for (size_t i = 0; i < (size_t)width * height; i++)
    {
      memcpy(out + 3 * i, p + 4 * i + 1, 3);      /* xRGB */
    }
  return image;
}

/* The pixels of an image as RGB on white, no larger than the guest takes. */
static uint8_t *rgbPixels(NSBitmapImageRep *image, NSInteger *width,
                          NSInteger *height)
{
  NSInteger w = [image pixelsWide], h = [image pixelsHigh];
  NSInteger spp = [image samplesPerPixel], bits = [image bitsPerSample];
  BOOL alpha = [image hasAlpha];
  BOOL alphaFirst = (([image bitmapFormat] & NSAlphaFirstBitmapFormat) != 0);
  BOOL straight = (([image bitmapFormat]
                    & NSAlphaNonpremultipliedBitmapFormat) != 0);
  NSInteger colours = spp - (alpha ? 1 : 0);
  double scale = 1;

  if (w <= 0 || h <= 0 || (colours != 1 && colours != 3) || bits > 16)
    {
      return NULL;
    }
  if ((double)w * h > MaxPixels)
    {
      scale = sqrt(MaxPixels / ((double)w * h));
    }
  if (MAX(w, h) * scale > MaxSide)
    {
      scale = MaxSide / (double)MAX(w, h);
    }
  *width = MAX((NSInteger)(w * scale), 1);
  *height = MAX((NSInteger)(h * scale), 1);

  uint8_t *out = malloc(*width * *height * 3);
  unsigned long most = (1ul << bits) - 1;
  BOOL black = [[image colorSpaceName] hasSuffix: @"BlackColorSpace"];

  for (NSInteger y = 0; out != NULL && y < *height; y++)
    {
      for (NSInteger x = 0; x < *width; x++)
        {
          NSUInteger sample[5] = { 0, 0, 0, 0, 0 };

          [image getPixel: sample
                      atX: x * w / *width
                        y: y * h / *height];
          double a = alpha
            ? sample[alphaFirst ? 0 : spp - 1] / (double)most : 1;

          for (int c = 0; c < 3; c++)
            {
              double v = sample[(alphaFirst ? 1 : 0) + (colours == 3 ? c : 0)]
                / (double)most;

              if (colours == 1 && black)
                {
                  v = 1 - v;
                }
              v = (straight ? v * a : v) + (1 - a);
              out[(y * *width + x) * 3 + c] = (uint8_t)(MIN(v, 1.0) * 255 + 0.5);
            }
        }
    }
  return out;
}

static void putRect(NSMutableData *data, NSInteger w, NSInteger h)
{
  put32(data, 0);
  put16(data, (uint32_t)h);
  put16(data, (uint32_t)w);
}

/* One row packed with PackBits. */
static void packBits(NSMutableData *out, const uint8_t *p, size_t n)
{
  for (size_t i = 0; i < n; )
    {
      size_t run = 1;

      while (run < 128 && i + run < n && p[i + run] == p[i])
        {
          run++;
        }
      if (run >= 3)
        {
          uint8_t two[2] = { (uint8_t)(257 - run), p[i] };

          [out appendBytes: two length: 2];
          i += run;
          continue;
        }
      /* Literally, up to the next run worth packing. */
      size_t count = run;

      while (i + count < n && count < 128
             && !(i + count + 2 < n && p[i + count] == p[i + count + 1]
                  && p[i + count] == p[i + count + 2]))
        {
          count++;
        }
      uint8_t head = (uint8_t)(count - 1);

      [out appendBytes: &head length: 1];
      [out appendBytes: p + i length: count];
      i += count;
    }
}

/* The start of a version 2 picture of w x h pixels. */
static NSMutableData *pictureStart(NSInteger w, NSInteger h)
{
  NSMutableData *pict = [NSMutableData data];

  put16(pict, 0);               /* size, which version 2 does not use */
  putRect(pict, w, h);
  put32(pict, 0x001102ff);      /* version 2 */
  put16(pict, 0x0c00);          /* header */
  put32(pict, 0xfffe0000);
  put32(pict, 72 << 16);
  put32(pict, 72 << 16);
  putRect(pict, w, h);
  put32(pict, 0);
  put16(pict, 0x001e);          /* default highlight */
  put16(pict, 0x0001);          /* clip to the frame */
  put16(pict, 10);
  putRect(pict, w, h);
  return pict;
}

static void pictureEnd(NSMutableData *pict)
{
  if ([pict length] & 1)
    {
      [pict appendBytes: "" length: 1];
    }
  put16(pict, 0x00ff);
}

/* A picture that holds the pixels as they are. */
static NSData *exactPicture(const uint8_t *rgb, NSInteger w, NSInteger h)
{
  NSMutableData *pict = pictureStart(w, h);
  NSInteger rowBytes = w * 4;

  put16(pict, 0x009a);          /* DirectBitsRect */
  put32(pict, 0x000000ff);
  put16(pict, (uint32_t)rowBytes | 0x8000);
  putRect(pict, w, h);
  put16(pict, 0);               /* version */
  put16(pict, rowBytes < 8 ? 1 : 4);   /* packed by component */
  put32(pict, 0);
  put32(pict, 72 << 16);
  put32(pict, 72 << 16);
  put16(pict, 16);              /* direct pixels */
  put16(pict, 32);
  put16(pict, 3);
  put16(pict, 8);
  put32(pict, 0);
  put32(pict, 0);
  put32(pict, 0);
  putRect(pict, w, h);          /* from */
  putRect(pict, w, h);          /* to */
  put16(pict, 0);               /* copy */

  uint8_t *planes = malloc(w * 3);
  NSMutableData *packed = [NSMutableData data];

  for (NSInteger y = 0; y < h; y++)
    {
      const uint8_t *row = rgb + y * w * 3;

      if (rowBytes < 8)
        {
          /* Too narrow to pack: whole pixels. */
          for (NSInteger x = 0; x < w; x++)
            {
              uint8_t pixel[4] = { 0, row[3 * x], row[3 * x + 1], row[3 * x + 2] };

              [pict appendBytes: pixel length: 4];
            }
          continue;
        }
      for (NSInteger x = 0; x < w; x++)
        {
          planes[x] = row[3 * x];
          planes[w + x] = row[3 * x + 1];
          planes[2 * w + x] = row[3 * x + 2];
        }
      [packed setLength: 0];
      packBits(packed, planes, w * 3);
      if (rowBytes > 250)
        {
          put16(pict, (uint32_t)[packed length]);
        }
      else
        {
          uint8_t count = (uint8_t)[packed length];

          [pict appendBytes: &count length: 1];
        }
      [pict appendData: packed];
    }
  free(planes);
  pictureEnd(pict);
  return pict;
}

/* Halves the pixels in place, each the mean of four. */
static void halve(uint8_t *rgb, NSInteger *width, NSInteger *height)
{
  NSInteger w = *width, h = *height;
  NSInteger to_w = MAX(w / 2, 1), to_h = MAX(h / 2, 1);

  for (NSInteger y = 0; y < to_h; y++)
    {
      for (NSInteger x = 0; x < to_w; x++)
        {
          NSInteger right = MIN(2 * x + 1, w - 1), below = MIN(2 * y + 1, h - 1);

          for (int c = 0; c < 3; c++)
            {
              rgb[(y * to_w + x) * 3 + c]
                = (rgb[(2 * y * w + 2 * x) * 3 + c]
                   + rgb[(2 * y * w + right) * 3 + c]
                   + rgb[(below * w + 2 * x) * 3 + c]
                   + rgb[(below * w + right) * 3 + c] + 2) / 4;
            }
        }
    }
  *width = to_w;
  *height = to_h;
}

/* The picture for the guest, as 'PICT', and then smaller ones of it, of which
   the guest takes the first it has room for. */
static void addPictures(NSMutableData *items, uint8_t *rgb, NSInteger w,
                        NSInteger h)
{
  for (;;)
    {
      NSData *pict = exactPicture(rgb, w, h);

      addItem(items, "PICT", pict);
      if ([pict length] <= SmallPicture || (w <= 64 && h <= 64))
        {
          break;
        }
      halve(rgb, &w, &h);
    }
}

#pragma mark - Both ways

static NSArray *imageTypes(void)
{
  return @[ NSTIFFPboardType, NSPasteboardTypePNG ];
}

/* What the pasteboard holds that the guest can take, as one value to compare
   with what was there before. */
static NSData *hostContent(NSPasteboard *board, NSData **rtf, NSString **text,
                           NSData **image)
{
  NSMutableData *content = [NSMutableData data];
  NSString *type = [board availableTypeFromArray: imageTypes()];

  *rtf = [board availableTypeFromArray: @[ NSRTFPboardType ]] != nil
    ? [board dataForType: NSRTFPboardType] : nil;
  *text = [board availableTypeFromArray: @[ NSStringPboardType ]] != nil
    ? [board stringForType: NSStringPboardType] : nil;
  *image = type != nil ? [board dataForType: type] : nil;
  if (*rtf != nil)
    {
      addItem(content, "rtf ", *rtf);
    }
  if (*text != nil)
    {
      addItem(content, "text", [*text dataUsingEncoding: NSUTF8StringEncoding]);
    }
  if (*image != nil)
    {
      addItem(content, "imag", *image);
    }
  return content;
}

static void fromGuest(NSPasteboard *board)
{
  NSData *items = nil, *text, *styl, *pixels;

  if (blueEmu->Scrap != NULL)
    {
      NSMutableData *buffer = [NSMutableData dataWithLength: BlueEmuScrapMax];
      uint32_t length = blueEmu->Scrap([buffer mutableBytes], BlueEmuScrapMax);

      [buffer setLength: length];
      items = length ? buffer : nil;
    }
  if (items == nil)
    {
      /* An emulator with the text only. */
      NSMutableData *buffer = [NSMutableData dataWithLength: MaxText];
      NSMutableData *only = [NSMutableData data];

      [buffer setLength: blueEmu->Clipboard([buffer mutableBytes], MaxText)];
      addItem(only, "TEXT", buffer);
      items = only;
    }

  text = item(items, "TEXT");
  styl = item(items, "styl");
  pixels = item(items, "Pixl");

  NSString *string = [text length] ? fromMacRoman(text) : nil;
  NSAttributedString *styled = string != nil && styl != nil
    ? styledText(text, styl, item(items, "Fnam")) : nil;
  NSBitmapImageRep *image = pixels != nil ? imageFromPixels(pixels) : nil;
  NSMutableArray *types = [NSMutableArray array];

  if (styled != nil)
    {
      [types addObject: NSRTFPboardType];
    }
  if (string != nil)
    {
      [types addObject: NSStringPboardType];
    }
  if (image != nil)
    {
      [types addObjectsFromArray: imageTypes()];
    }
  if ([types count] == 0)
    {
      return;
    }
  [board declareTypes: types owner: nil];
  if (styled != nil)
    {
      [board setData: [styled RTFFromRange: NSMakeRange(0, [styled length])
                        documentAttributes: @{}]
             forType: NSRTFPboardType];
    }
  if (string != nil)
    {
      [board setString: string forType: NSStringPboardType];
    }
  if (image != nil)
    {
      [board setData: [image TIFFRepresentationUsingCompression: NSTIFFCompressionLZW
                                                         factor: 0]
             forType: NSTIFFPboardType];
      [board setData: [image representationUsingType: NSPNGFileType
                                          properties: @{}]
             forType: NSPasteboardTypePNG];
    }

  NSData *rtf, *picture;
  NSString *plain;

  shared = hostContent(board, &rtf, &plain, &picture);
}

/* NO when the program that copied has said what it has but not yet given it:
   to be tried again. */
static BOOL toGuest(NSPasteboard *board)
{
  NSData *rtf, *picture;
  NSString *string;
  NSData *content = hostContent(board, &rtf, &string, &picture);

  if (([board availableTypeFromArray: @[ NSStringPboardType ]] != nil
       && string == nil)
      || ([board availableTypeFromArray: @[ NSRTFPboardType ]] != nil
          && rtf == nil)
      || ([board availableTypeFromArray: imageTypes()] != nil
          && picture == nil))
    {
      return NO;
    }
  if ([content length] == 0 || [content isEqualToData: shared])
    {
      return YES;
    }
  shared = content;

  NSMutableData *items = [NSMutableData data];
  NSAttributedString *styled = rtf != nil
    ? [[NSAttributedString alloc] initWithRTF: rtf documentAttributes: NULL]
    : nil;

  if ([styled length] > 0)
    {
      addStyledText(items, styled);
    }
  if (item(items, "TEXT") == nil && [string length] > 0)
    {
      NSData *data = toMacRoman(string);

      addItem(items, "TEXT", [data subdataWithRange:
                               NSMakeRange(0, MIN([data length],
                                                  (NSUInteger)MaxText))]);
    }
  if (picture != nil)
    {
      NSBitmapImageRep *image = [NSBitmapImageRep imageRepWithData: picture];
      NSInteger width, height;
      uint8_t *rgb = image != nil ? rgbPixels(image, &width, &height) : NULL;

      if (rgb != NULL)
        {
          addPictures(items, rgb, width, height);
          free(rgb);
        }
    }
  if ([items length] == 0)
    {
      return YES;
    }
  if (blueEmu->SetScrap == NULL
      || !blueEmu->SetScrap([items bytes], (uint32_t)[items length]))
    {
      NSData *data = item(items, "TEXT");

      if (data != nil)
        {
          blueEmu->SetClipboard([data bytes], (uint32_t)[data length]);
        }
    }
  return YES;
}

void BlueClipboardSync(void)
{
  static uint32_t guestSerial;
  static NSInteger hostCount = -1;
  static int tries;
  NSPasteboard *board = [NSPasteboard generalPasteboard];
  uint32_t serial = blueEmu->ClipboardSerial();

  if (serial != guestSerial)
    {
      guestSerial = serial;
      fromGuest(board);
      hostCount = [board changeCount];
    }
  else if ([board changeCount] != hostCount)
    {
      /* Give up on a program that never gives it. */
      if (toGuest(board) || ++tries > 100)
        {
          hostCount = [board changeCount];
          tries = 0;
        }
    }
}
