/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import "BlueBackends.h"
#import <AppKit/AppKit.h>

#import "BlueClipboard.h"

enum { MaxText = 256 * 1024 };

/* What both sides hold, as far as is known; so that nothing goes back to
   where it came from. */
static NSString *shared;

static void fromGuest(NSPasteboard *board)
{
  static char bytes[MaxText];
  uint32_t length = blueEmu->Clipboard(bytes, sizeof(bytes));
  NSString *text = [[NSString alloc] initWithBytes: bytes
                                            length: length
                                          encoding: NSMacOSRomanStringEncoding];

  if ([text length] == 0)
    {
      return;
    }
  shared = [text stringByReplacingOccurrencesOfString: @"\r" withString: @"\n"];
  [board declareTypes: [NSArray arrayWithObject: NSStringPboardType] owner: nil];
  [board setString: shared forType: NSStringPboardType];
}

static void toGuest(NSPasteboard *board)
{
  if ([board availableTypeFromArray:
         [NSArray arrayWithObject: NSStringPboardType]] == nil)
    {
      return;
    }
  NSString *text = [[board stringForType: NSStringPboardType]
                     stringByReplacingOccurrencesOfString: @"\r\n"
                                               withString: @"\n"];
  if ([text length] == 0 || [text isEqualToString: shared])
    {
      return;
    }
  shared = text;

  /* Accents written as separate marks have no MacRoman form. */
  NSData *data = [[[text precomposedStringWithCanonicalMapping]
                    stringByReplacingOccurrencesOfString: @"\n"
                                              withString: @"\r"]
                   dataUsingEncoding: NSMacOSRomanStringEncoding
                allowLossyConversion: YES];
  if (data != nil)
    {
      blueEmu->SetClipboard([data bytes], MIN([data length], (NSUInteger)MaxText));
    }
}

void BlueClipboardSync(void)
{
  static uint32_t guestSerial;
  static NSInteger hostCount = -1;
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
      hostCount = [board changeCount];
      toGuest(board);
    }
}
