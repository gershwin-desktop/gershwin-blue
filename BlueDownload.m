/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueDownload.h"

/* Anything this large is a system disk; the rest are ROMs and drivers. */
static const long long DiskSize = 10 * 1000 * 1000;

/* Runs a tool to completion, with its output going to a file if given;
   returns its exit status. */
static int Run(NSArray *command, NSString *output, NSTask * __strong *running)
{
  NSTask *task = [[NSTask alloc] init];

  [task setLaunchPath: @"/usr/bin/env"];
  [task setArguments: command];
  if (output != nil)
    {
      [[NSFileManager defaultManager] createFileAtPath: output contents: nil
                                            attributes: nil];
      [task setStandardOutput:
              [NSFileHandle fileHandleForWritingAtPath: output]];
    }
  *running = task;
  [task launch];
  [task waitUntilExit];
  return [task terminationStatus];
}

static unsigned long long SizeOf(NSString *path)
{
  return [[[NSFileManager defaultManager] fileAttributesAtPath: path
                                                  traverseLink: YES] fileSize];
}

static BOOL IsDisk(NSDictionary *item)
{
  return [[item objectForKey: @"size"] longLongValue] >= DiskSize;
}

@implementation BlueDownload
{
  NSString *folder;
  NSArray *items;
  NSTask *task;
  NSTimer *timer;
  NSString *part;
  unsigned long long partSize;
  NSString *partName;
  volatile BOOL stopped;
  void (^report)(NSString *, double);
  void (^finished)(NSString *);
}

- (instancetype) initWithFolder: (NSString *)path items: (NSArray *)list
{
  if ((self = [super init]))
    {
      folder = path;
      items = list;
    }
  return self;
}

- (NSString *) path: (NSString *)name
{
  return [folder stringByAppendingPathComponent: name];
}

- (BOOL) has: (NSString *)name
{
  return [[NSFileManager defaultManager] fileExistsAtPath: [self path: name]];
}

- (NSString *) original: (NSDictionary *)item
{
  return [[self path: [item objectForKey: @"file"]]
           stringByAppendingString: @".original"];
}

/* Whether what came for this disk is still here, whole.  The checksum is
   looked at when it is used. */
- (BOOL) keeps: (NSDictionary *)item
{
  return SizeOf([self original: item])
    == (unsigned long long)[[item objectForKey: @"size"] longLongValue];
}

- (BOOL) needed
{
  for (NSDictionary *item in items)
    {
      if (![self has: [item objectForKey: @"file"]])
        {
          return YES;
        }
    }
  return NO;
}

- (unsigned long long) bytesToFetch
{
  unsigned long long bytes = 0;

  for (NSDictionary *item in items)
    {
      if (![self has: [item objectForKey: @"file"]] && ![self keeps: item])
        {
          bytes += [[item objectForKey: @"size"] longLongValue];
        }
    }
  return bytes;
}

- (NSString *) spaceProblem
{
  unsigned long long need = 100 * 1000 * 1000;

  for (NSDictionary *item in items)
    {
      unsigned long long size = [[item objectForKey: @"size"] longLongValue];

      if ([self has: [item objectForKey: @"file"]])
        {
          continue;
        }
      if (![self keeps: item])
        {
          need += size;
        }
      /* Disk images shrink to about a third when archived; a plain one is
         there twice, as itself and as it came. */
      if ([item objectForKey: @"member"] != nil)
        {
          need += size * 4;
        }
      else if (IsDisk(item))
        {
          need += size;
        }
    }
  [[NSFileManager defaultManager] createDirectoryAtPath: folder
    withIntermediateDirectories: YES attributes: nil error: NULL];
  NSDictionary *disk = [[NSFileManager defaultManager]
    attributesOfFileSystemForPath: folder error: NULL];
  unsigned long long space
    = [[disk objectForKey: NSFileSystemFreeSize] unsignedLongLongValue];

  if (disk == nil || space >= need)
    {
      return nil;
    }
  return [NSString stringWithFormat:
    NSLocalizedString(@"Setting up needs about %d MB of free space, and there "
                      @"are %d MB. Free some space, then try again.", @""),
    (int)(need / 1000000), (int)(space / 1000000)];
}

- (BOOL) hasDisks
{
  for (NSDictionary *item in items)
    {
      if (IsDisk(item) && [self has: [item objectForKey: @"file"]])
        {
          return YES;
        }
    }
  return NO;
}

- (BOOL) canRestore
{
  for (NSDictionary *item in items)
    {
      if (IsDisk(item) && ![self keeps: item])
        {
          return NO;
        }
    }
  return YES;
}

- (void) resetDisks
{
  NSFileManager *files = [NSFileManager defaultManager];
  NSString *trash = [NSHomeDirectory() stringByAppendingPathComponent: @".Trash"];
  NSDateFormatter *format = [[NSDateFormatter alloc] init];

  [format setDateFormat: @"yyyy-MM-dd HH.mm.ss"];
  [files createDirectoryAtPath: trash withIntermediateDirectories: YES
                    attributes: nil error: NULL];
  for (NSDictionary *item in items)
    {
      NSString *name = [item objectForKey: @"file"];

      if (!IsDisk(item) || ![self has: name])
        {
          continue;
        }
      NSString *to = [trash stringByAppendingPathComponent:
        [NSString stringWithFormat: @"%@ %@.%@",
          [name stringByDeletingPathExtension],
          [format stringFromDate: [NSDate date]], [name pathExtension]]];

      if (![files moveItemAtPath: [self path: name] toPath: to error: NULL])
        {
          NSLog(@"Blue: %@ could not be moved to the Trash", name);
        }
    }
}

- (BOOL) check: (NSString *)path sum: (NSString *)sum
{
  NSString *sumFile = [path stringByAppendingString: @".sha256"];
  BOOL ran = Run(@[ @"sha256sum", path ], sumFile, &task) == 0;
  NSString *got = [NSString stringWithContentsOfFile: sumFile
                                            encoding: NSUTF8StringEncoding
                                               error: NULL];

  [[NSFileManager defaultManager] removeItemAtPath: sumFile error: NULL];
  return ran && [got hasPrefix: sum];
}

/* Why curl gave up, in words. */
static NSString *Trouble(int status, NSString *what)
{
  NSString *why;

  switch (status)
    {
    case 5: case 6: case 7:
      why = NSLocalizedString(@"The server could not be reached. Is this "
        @"computer connected to the internet?", @"");
      break;
    case 23:
      why = NSLocalizedString(@"It could not be written. Is the disk full?", @"");
      break;
    case 22:
      why = NSLocalizedString(@"The server does not have it any more, or "
        @"refused to send it.", @"");
      break;
    default:
      why = NSLocalizedString(@"The connection was lost.", @"");
      break;
    }
  return [NSString stringWithFormat:
    NSLocalizedString(@"The %@ could not be downloaded. %@", @""), what, why];
}

/* Downloads "item" to "to", going on with what is there; returns what went
   wrong, or nil. */
- (NSString *) fetch: (NSDictionary *)item to: (NSString *)to
{
  NSFileManager *files = [NSFileManager defaultManager];
  NSString *what = [item objectForKey: @"what"];
  unsigned long long size = [[item objectForKey: @"size"] longLongValue];

  @synchronized (self)
    {
      part = to;
      partSize = size;
      partName = what;
    }
  /* Twice: what was there before may not be a good start. */
  for (int attempt = 0; attempt < 2 && !stopped; attempt++)
    {
      if (SizeOf(to) < size)
        {
          int status = Run(@[ @"curl", @"-fsSL", @"--proto", @"=https",
            @"--connect-timeout", @"30", @"--speed-limit", @"100",
            @"--speed-time", @"60", @"-C", @"-", @"-o", to,
            [item objectForKey: @"url"] ], nil, &task);

          /* 33 and 36: it cannot go on from there. */
          if (status == 33 || status == 36)
            {
              [files removeItemAtPath: to error: NULL];
              continue;
            }
          if (status != 0)
            {
              return Trouble(status, what);
            }
        }
      if ([self check: to sum: [item objectForKey: @"sha256"]])
        {
          return nil;
        }
      [files removeItemAtPath: to error: NULL];
    }
  return [NSString stringWithFormat:
    NSLocalizedString(@"The %@ arrived damaged.", @""), what];
}

/* Whether there is space for what an archive holds, which can be many times
   its own size. */
- (BOOL) room: (NSString *)member in: (NSString *)archive
{
  NSString *listing = [archive stringByAppendingString: @".list"];
  BOOL listed = Run(@[ @"bsdtar", @"-tvf", archive, member ], listing, &task)
    == 0;
  NSString *line = [NSString stringWithContentsOfFile: listing
                                             encoding: NSUTF8StringEncoding
                                                error: NULL];
  unsigned long long size = 0, space = [[[[NSFileManager defaultManager]
    attributesOfFileSystemForPath: folder error: NULL]
    objectForKey: NSFileSystemFreeSize] unsignedLongLongValue];
  int field = 0;

  [[NSFileManager defaultManager] removeItemAtPath: listing error: NULL];
  /* The fifth field of the line is the size. */
  for (NSString *word in [line componentsSeparatedByString: @" "])
    {
      if ([word length] && ++field == 5)
        {
          size = [word longLongValue];
          break;
        }
    }
  return !listed || space == 0 || space > size + 50 * 1000 * 1000;
}

/* Makes the file the backend wants out of what came. */
- (BOOL) make: (NSDictionary *)item from: (NSString *)source
{
  NSFileManager *files = [NSFileManager defaultManager];
  NSString *to = [self path: [item objectForKey: @"file"]];
  NSString *member = [item objectForKey: @"member"];
  NSString *out = [to stringByAppendingString: @".unpacked"];

  [files removeItemAtPath: out error: NULL];
  if (member != nil && ![self room: member in: source])
    {
      return NO;
    }
  @synchronized (self)
    {
      part = nil;
      partName = [item objectForKey: @"what"];
    }
  BOOL ok = member != nil
    ? Run(@[ @"bsdtar", @"-xOf", source, member ], out, &task) == 0
    : [files copyPath: source toPath: out handler: nil];

  ok = ok && !stopped && [files moveItemAtPath: out toPath: to error: NULL];
  if (!ok)
    {
      [files removeItemAtPath: out error: NULL];
    }
  return ok;
}

/* Runs on a background thread; returns what went wrong, or nil. */
- (NSString *) work
{
  NSFileManager *files = [NSFileManager defaultManager];

  [files createDirectoryAtPath: folder withIntermediateDirectories: YES
                    attributes: nil error: NULL];
  for (NSDictionary *item in items)
    {
      NSString *name = [item objectForKey: @"file"];
      NSString *what = [item objectForKey: @"what"];
      NSString *original = [self original: item];

      if (stopped || [self has: name])
        {
          continue;
        }
      if ([self keeps: item]
          && ![self check: original sum: [item objectForKey: @"sha256"]])
        {
          [files removeItemAtPath: original error: NULL];
        }
      if (![self keeps: item])
        {
          NSString *coming = [[self path: name]
                               stringByAppendingString: @".download"];
          NSString *wrong = [self fetch: item to: coming];

          if (wrong != nil)
            {
              return wrong;
            }
          if (!IsDisk(item) && [item objectForKey: @"member"] == nil)
            {
              if (![files moveItemAtPath: coming toPath: [self path: name]
                                   error: NULL])
                {
                  return [NSString stringWithFormat:
                    NSLocalizedString(@"The %@ could not be saved.", @""), what];
                }
              continue;
            }
          [files removeItemAtPath: original error: NULL];
          if (![files moveItemAtPath: coming toPath: original error: NULL])
            {
              return [NSString stringWithFormat:
                NSLocalizedString(@"The %@ could not be saved.", @""), what];
            }
        }
      if (![self make: item from: original])
        {
          return [NSString stringWithFormat:
            NSLocalizedString(@"The %@ could not be unpacked. Is the disk "
                              @"full?", @""), what];
        }
      /* Only a disk is worth keeping twice. */
      if (!IsDisk(item))
        {
          [files removeItemAtPath: original error: NULL];
        }
    }
  return nil;
}

- (void) tick: (NSTimer *)t
{
  NSString *path, *name;
  unsigned long long size;

  @synchronized (self)
    {
      path = part;
      name = partName;
      size = partSize;
    }
  if (path == nil)
    {
      if (name != nil)
        {
          report([NSString stringWithFormat:
            NSLocalizedString(@"Unpacking the %@...", @""), name], 1.0);
        }
      return;
    }
  unsigned long long have = SizeOf(path);

  report([NSString stringWithFormat:
    NSLocalizedString(@"Downloading the %@: %d of %d MB", @""), name,
    (int)(have / 1000000), (int)((size + 999999) / 1000000)],
    (double)have / size);
}

- (void) start: (void (^)(NSString *, double))progress
          done: (void (^)(NSString *))done
{
  report = progress;
  finished = done;
  stopped = NO;
  part = partName = nil;
  timer = [NSTimer scheduledTimerWithTimeInterval: 0.25 target: self
    selector: @selector(tick:) userInfo: nil repeats: YES];
  [NSThread detachNewThreadSelector: @selector(thread) toTarget: self
                         withObject: nil];
}

- (void) thread
{
  @autoreleasepool
    {
      [self performSelectorOnMainThread: @selector(ended:)
                             withObject: [self work] waitUntilDone: NO];
    }
}

- (void) ended: (NSString *)error
{
  [timer invalidate];
  if (!stopped)
    {
      finished(error);
    }
}

- (void) stop
{
  stopped = YES;
  [timer invalidate];
  if ([task isRunning])
    {
      [task terminate];
    }
}
@end
