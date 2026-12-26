/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueStorage.h"
#import "BlueWindows.h"

#include "BlueDisk.h"

@implementation BlueStorage
{
  NSString *running;
  NSMutableArray *disks;
  NSWindow *window;
  NSTableView *table;
  NSTextField *status;
  NSButton *fetch, *remove;
  NSString *fetching;   /* the cache being downloaded, or nil */
  volatile BOOL stop;
}

static NSString *Root(void)
{
  return [[NSSearchPathForDirectoriesInDomains(
    NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject]
    stringByAppendingPathComponent: @"Blue"];
}

- (instancetype) initWithBackend: (NSString *)name
{
  if ((self = [super init]))
    {
      running = [name copy];
    }
  return self;
}

/* A description's "key value" lines. */
static NSString *Value(NSString *description, NSString *key)
{
  NSString *start = [key stringByAppendingString: @" "];

  for (NSString *line in [description componentsSeparatedByString: @"\n"])
    {
      if ([line hasPrefix: start])
        {
          return [line substringFromIndex: [start length]];
        }
    }
  return nil;
}

/* Whether one of the running backend's drives holds the disk. */
- (BOOL) inDrive: (NSString *)cache
{
  NSString *media = [[Root() stringByAppendingPathComponent: running]
                      stringByAppendingPathComponent: @"media"];

  for (NSString *file in [[NSFileManager defaultManager]
                           directoryContentsAtPath: media])
    {
      if ([[file pathExtension] isEqualToString: @"blueslot"]
          && [Value([NSString stringWithContentsOfFile:
                      [media stringByAppendingPathComponent: file]
                      encoding: NSUTF8StringEncoding error: NULL], @"cache")
               isEqualToString: cache])
        {
          return YES;
        }
    }
  return NO;
}

/* "cache" is a path without suffix. */
- (NSDictionary *) disk: (NSString *)cache backend: (NSString *)backend
{
  NSData *map = [NSData dataWithContentsOfFile:
                  [cache stringByAppendingPathExtension: @"map"]];
  NSString *description = [NSString stringWithContentsOfFile:
    [cache stringByAppendingPathExtension: @"disk"]
    encoding: NSUTF8StringEncoding error: NULL];
  NSString *name = [cache lastPathComponent];
  long long size = [Value(description, @"size") longLongValue];
  long long piece = [Value(description, @"chunksize") longLongValue];
  const char *bytes = [map bytes];
  long long have = 0;

  for (NSUInteger i = 0; i < [map length]; i++)
    {
      have += bytes[i] != 0;
    }
  /* Named "title-size" for a CD or floppy, else the library disk. */
  NSRange dash = [name rangeOfString: @"-" options: NSBackwardsSearch];
  if (dash.location != NSNotFound
      && [[name substringFromIndex: NSMaxRange(dash)] longLongValue] > 0)
    {
      name = [name substringToIndex: dash.location];
    }
  else
    {
      name = [name stringByReplacingOccurrencesOfString: @"InfiniteHD"
                                             withString: @"Infinite HD"];
    }

  NSString *amount;
  BOOL complete = NO;
  if (size > 0 && piece > 0)
    {
      long long pieces = (size + piece - 1) / piece;

      complete = have >= pieces;
      amount = complete
        ? [NSString stringWithFormat: @"all %.0f MB", size / 1e6]
        : [NSString stringWithFormat: @"%.0f of %.0f MB",
            MIN(have * piece, size) / 1e6, size / 1e6];
    }
  else
    {
      /* From before descriptions were kept. */
      NSDictionary *a = [[NSFileManager defaultManager]
        attributesOfItemAtPath: [cache stringByAppendingPathExtension: @"map"]
                         error: NULL];
      amount = [a fileSize] ? @"partly" : @"nothing";
    }
  return @{ @"name": name, @"backend": backend, @"amount": amount,
            @"cache": cache,
            /* An earlier version of the library disk cannot be completed. */
            @"old": @([name rangeOfString: @" old "].location != NSNotFound),
            @"can": @(description != nil && !complete
                      && [name rangeOfString: @" old "].location == NSNotFound),
            @"complete": @(complete) };
}

- (void) reload
{
  NSFileManager *files = [NSFileManager defaultManager];
  NSInteger row = [table selectedRow];

  disks = [NSMutableArray array];
  for (NSString *backend in [[files directoryContentsAtPath: Root()]
                              sortedArrayUsingSelector: @selector(compare:)])
    {
      NSString *folder = [[[Root() stringByAppendingPathComponent: backend]
        stringByAppendingPathComponent: @"media"]
        stringByAppendingPathComponent: @"cache"];

      for (NSString *file in [[files directoryContentsAtPath: folder]
                               sortedArrayUsingSelector: @selector(compare:)])
        {
          if ([[file pathExtension] isEqualToString: @"data"])
            {
              [disks addObject:
                [self disk: [folder stringByAppendingPathComponent:
                                      [file stringByDeletingPathExtension]]
                   backend: backend]];
            }
        }
    }
  [table reloadData];
  if (row >= 0 && row < (NSInteger)[disks count])
    {
      [table selectRowIndexes: [NSIndexSet indexSetWithIndex: row]
         byExtendingSelection: NO];
    }
  [self enable];
}

- (NSDictionary *) selected
{
  NSInteger row = [table selectedRow];

  return row >= 0 && row < (NSInteger)[disks count]
    ? [disks objectAtIndex: row] : nil;
}

- (void) enable
{
  NSDictionary *disk = [self selected];

  [fetch setTitle: fetching ? @"Stop" : @"Download Rest"];
  [fetch setEnabled: fetching != nil || [[disk objectForKey: @"can"] boolValue]];
  [remove setEnabled: disk != nil
    && ![[disk objectForKey: @"cache"] isEqualToString: fetching]];
}

- (NSInteger) numberOfRowsInTableView: (NSTableView *)view
{
  return [disks count];
}

- (id) tableView: (NSTableView *)view
  objectValueForTableColumn: (NSTableColumn *)column row: (NSInteger)row
{
  return [[disks objectAtIndex: row] objectForKey: [column identifier]];
}

- (void) tableViewSelectionDidChange: (NSNotification *)note
{
  NSDictionary *disk = [self selected];

  if (fetching == nil)
    {
      [status setStringValue:
        disk && ![[disk objectForKey: @"can"] boolValue]
          && ![[disk objectForKey: @"complete"] boolValue]
          ? ([[disk objectForKey: @"old"] boolValue]
               ? @"An earlier version, kept. It can only be removed."
               : @"Insert it once to be able to download the rest.") : @""];
    }
  [self enable];
}

- (void) progress: (NSString *)text
{
  [status setStringValue: text];
  [self reload];
}

- (void) fetched: (NSString *)text
{
  fetching = nil;
  [self progress: text];
}

/* Whether a whole disk has the checksum its source gives, if any. */
- (BOOL) matches: (NSString *)cache
{
  NSString *md5 = Value([NSString stringWithContentsOfFile:
    [cache stringByAppendingPathExtension: @"disk"]
    encoding: NSUTF8StringEncoding error: NULL], @"md5");

  if (![md5 length])
    {
      return YES;
    }
  NSTask *task = [[NSTask alloc] init];
  NSPipe *pipe = [NSPipe pipe];
  [task setLaunchPath: @"/usr/bin/env"];
  [task setArguments: @[ @"md5sum",
    [cache stringByAppendingPathExtension: @"data"] ]];
  [task setStandardOutput: pipe];
  [task launch];
  NSData *out = [[pipe fileHandleForReading] readDataToEndOfFile];
  [task waitUntilExit];
  return [[[NSString alloc] initWithData: out encoding: NSUTF8StringEncoding]
           hasPrefix: md5];
}

/* Runs on a thread of its own, one piece at a time. */
- (void) download: (NSString *)cache
{
  @autoreleasepool
    {
      BlueDisk *disk = BlueDiskOpen([[cache
        stringByAppendingPathExtension: @"disk"] fileSystemRepresentation]);
      long long pieces = disk ? BlueDiskPieces(disk) : 0;
      long long i = 0;
      NSDate *shown = [NSDate date];

      while (i < pieces && !stop && BlueDiskFetch(disk, i))
        {
          i++;
          if (-[shown timeIntervalSinceNow] > 1)
            {
              shown = [NSDate date];
              [self performSelectorOnMainThread: @selector(progress:)
                withObject: [NSString stringWithFormat: @"Downloading: %lld%%",
                              i * 100 / pieces]
                waitUntilDone: NO];
            }
        }
      if (disk != NULL)
        {
          BlueDiskClose(disk);
        }
      BOOL wrong = disk && i == pieces && ![self matches: cache];
      [self performSelectorOnMainThread: @selector(fetched:)
        withObject: wrong ? @"It does not match the checksum. Remove it."
          : disk && i == pieces ? @"Downloaded."
          : stop ? @"Stopped. What has come is kept."
          : @"The download failed. What has come is kept."
        waitUntilDone: NO];
    }
}

- (void) fetch: (id)sender
{
  if (fetching != nil)
    {
      stop = YES;
      return;
    }
  fetching = [[[self selected] objectForKey: @"cache"] copy];
  if (fetching == nil)
    {
      return;
    }
  stop = NO;
  [status setStringValue: @"Downloading..."];
  [self enable];
  [NSThread detachNewThreadSelector: @selector(download:) toTarget: self
                         withObject: fetching];
}

- (void) remove: (id)sender
{
  NSDictionary *disk = [self selected];
  NSString *cache = [disk objectForKey: @"cache"];

  if (cache == nil || [cache isEqualToString: fetching])
    {
      return;
    }
  if ([[disk objectForKey: @"backend"] isEqualToString: running]
      && [self inDrive: cache])
    {
      [status setStringValue: @"It is in a drive. Eject it first."];
      return;
    }
  if (NSRunAlertPanel(@"Remove this disk?",
        @"What was downloaded of \"%@\" is deleted, with any changes made "
        @"to it.", @"Remove", @"Cancel", nil,
        [disk objectForKey: @"name"]) != NSAlertDefaultReturn)
    {
      return;
    }
  for (NSString *suffix in @[ @"data", @"map", @"disk", @"stale" ])
    {
      [[NSFileManager defaultManager] removeItemAtPath:
        [cache stringByAppendingPathExtension: suffix] error: NULL];
    }
  [status setStringValue: @"Removed."];
  [self reload];
}

- (void) build
{
  window = [[NSWindow alloc] initWithContentRect: NSMakeRect(0, 0, 520, 320)
    styleMask: NSTitledWindowMask | NSClosableWindowMask
      backing: NSBackingStoreBuffered defer: NO];
  [window setTitle: @"Downloaded Disks"];
  [window setReleasedWhenClosed: NO];
  [window setLevel: NSFloatingWindowLevel];
  NSView *view = [window contentView];

  NSScrollView *scroll = [[NSScrollView alloc]
    initWithFrame: NSMakeRect(20, 80, 480, 220)];
  table = [[NSTableView alloc] initWithFrame: [[scroll contentView] bounds]];
  for (NSArray *c in @[ @[ @"name", @"Disk", @230 ],
                        @[ @"backend", @"Backend", @110 ],
                        @[ @"amount", @"Downloaded", @130 ] ])
    {
      NSTableColumn *column = [[NSTableColumn alloc]
        initWithIdentifier: [c objectAtIndex: 0]];

      [[column headerCell] setStringValue: [c objectAtIndex: 1]];
      [column setWidth: [[c objectAtIndex: 2] doubleValue]];
      [column setEditable: NO];
      [table addTableColumn: column];
    }
  [table setDataSource: (id)self];
  [table setDelegate: (id)self];
  [scroll setDocumentView: table];
  [scroll setHasVerticalScroller: YES];
  [view addSubview: scroll];

  status = [[NSTextField alloc] initWithFrame: NSMakeRect(20, 48, 480, 22)];
  [status setBezeled: NO];
  [status setDrawsBackground: NO];
  [status setEditable: NO];
  [view addSubview: status];

  remove = [[NSButton alloc] initWithFrame: NSMakeRect(20, 16, 100, 24)];
  [remove setTitle: @"Remove"];
  [remove setTarget: self];
  [remove setAction: @selector(remove:)];
  [view addSubview: remove];

  fetch = [[NSButton alloc] initWithFrame: NSMakeRect(370, 16, 130, 24)];
  [fetch setTarget: self];
  [fetch setAction: @selector(fetch:)];
  [view addSubview: fetch];
  [window center];
}

- (void) show
{
  if (window == nil)
    {
      [self build];
    }
  [self reload];
  [NSApp activateIgnoringOtherApps: YES];
  BlueStandApart(window);
  [window makeKeyAndOrderFront: nil];
}

@end
