/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A link comes from the guest, which runs programs from anywhere, so it is
 * not trusted: only web and mail addresses are taken, of printable characters
 * only, a mail address cannot ask for files to be attached, and it goes to
 * the desktop as a URL, never through a shell.
 */

#import "BlueBackends.h"
#import <AppKit/AppKit.h>

#import "BlueLinks.h"

enum { MaxLink = 2048 };

/* What Workspace answers over Distributed Objects. */
@protocol BlueLinkOpening
- (BOOL)application: (NSApplication *)app openURL: (NSURL *)url;
@end

/* Workspace knows the person's browser and mail program; it may be slow to
   answer or ask, which must not hold up Blue. */
@interface BlueLinkOpener : NSObject
+ (void)open: (NSURL *)url;
@end

@implementation BlueLinkOpener

+ (void)openWithAppKit: (NSURL *)url
{
  if (![[NSWorkspace sharedWorkspace] openURL: url])
    {
      NSLog(@"Blue: nothing here opens %@", url);
      NSBeep();
    }
}

+ (void)open: (NSURL *)url
{
  @autoreleasepool
    {
      BOOL opened = NO;

      @try
        {
          id workspace = [NSConnection
            rootProxyForConnectionWithRegisteredName: @"Workspace" host: @""];

          if (workspace != nil)
            {
              opened = [(id<BlueLinkOpening>)workspace application: nil
                                                           openURL: url];
            }
        }
      @catch (NSException *e)
        {
          NSLog(@"Blue: Workspace could not open %@: %@", url, e);
        }
      if (!opened)
        {
          [self performSelectorOnMainThread: @selector(openWithAppKit:)
                                 withObject: url
                              waitUntilDone: NO];
        }
    }
}

@end

/* The URL for what the guest asked for, or nil when it is not to be opened. */
static NSURL *linkURL(NSData *data)
{
  NSString *link = [[NSString alloc] initWithData: data
                                         encoding: NSMacOSRomanStringEncoding];
  NSMutableString *clean = [NSMutableString string];

  link = [link stringByTrimmingCharactersInSet:
                 [NSCharacterSet whitespaceAndNewlineCharacterSet]];
  if ([link hasPrefix: @"<"] && [link hasSuffix: @">"] && [link length] > 2)
    {
      link = [link substringWithRange: NSMakeRange(1, [link length] - 2)];
    }
  for (NSUInteger i = 0; i < [link length]; i++)
    {
      unichar c = [link characterAtIndex: i];

      if (c < 0x20 || c == 0x7f)
        {
          return nil;
        }
      if (c == ' ' || c >= 0x80 || c == '"' || c == '<' || c == '>')
        {
          for (const char *byte = [[link substringWithRange:
                                           NSMakeRange(i, 1)] UTF8String];
               byte != NULL && *byte != 0; byte++)
            {
              [clean appendFormat: @"%%%02X", (unsigned char)*byte];
            }
        }
      else
        {
          [clean appendFormat: @"%C", c];
        }
    }

  NSRange colon = [clean rangeOfString: @":"];

  if (colon.location == NSNotFound)
    {
      return nil;
    }
  NSString *scheme = [[clean substringToIndex: colon.location] lowercaseString];

  if ([scheme isEqualToString: @"mailto"])
    {
      /* Keep what says whom and what, and nothing a mail program might take
         as a file to attach. */
      NSRange query = [clean rangeOfString: @"?"];

      if (query.location != NSNotFound)
        {
          NSMutableArray *kept = [NSMutableArray array];

          for (NSString *field in [[clean substringFromIndex: NSMaxRange(query)]
                                    componentsSeparatedByString: @"&"])
            {
              NSString *name = [[[field componentsSeparatedByString: @"="]
                                  objectAtIndex: 0] lowercaseString];

              if ([@[ @"subject", @"body", @"to", @"cc", @"bcc" ]
                    containsObject: name])
                {
                  [kept addObject: field];
                }
            }
          [clean deleteCharactersInRange:
                   NSMakeRange(query.location,
                               [clean length] - query.location)];
          if ([kept count])
            {
              [clean appendFormat: @"?%@",
                     [kept componentsJoinedByString: @"&"]];
            }
        }
      return [NSURL URLWithString: clean];
    }
  if (![scheme isEqualToString: @"http"] && ![scheme isEqualToString: @"https"])
    {
      return nil;
    }
  NSURL *url = [NSURL URLWithString: clean];

  return [[url host] length] ? url : nil;
}

void BlueLinksSync(void)
{
  static NSDate *last;
  char bytes[MaxLink];

  if (blueEmu->Link == NULL)
    {
      return;
    }
  uint32_t length = blueEmu->Link(bytes, sizeof(bytes));

  if (length == 0)
    {
      return;
    }
  /* One a second at most, so that a program cannot flood the desktop. */
  if (last != nil && -[last timeIntervalSinceNow] < 1)
    {
      return;
    }
  NSURL *url = linkURL([NSData dataWithBytes: bytes length: length]);

  if (url == nil)
    {
      NSLog(@"Blue: not opening a link that is not a web or mail address");
      return;
    }
  last = [NSDate date];
  [NSThread detachNewThreadSelector: @selector(open:)
                           toTarget: [BlueLinkOpener class]
                         withObject: url];
}
