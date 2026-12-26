/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import "BlueDownload.h"

/* Runs a tool to completion, with its output going to a file if given. */
static BOOL Run(NSArray *command, NSString *output, NSTask * __strong *running)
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
  return [task terminationStatus] == 0;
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
  BOOL stopped;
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

- (BOOL) has: (NSString *)name
{
  return [[NSFileManager defaultManager]
           fileExistsAtPath: [folder stringByAppendingPathComponent: name]];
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

/* Downloads to name.download and checks it; returns that path or nil. */
- (NSString *) fetch: (NSString *)url sum: (NSString *)sum
                size: (unsigned long long)size name: (NSString *)name
{
  NSString *to = [folder stringByAppendingPathComponent:
                   [name stringByAppendingString: @".download"]];
  NSString *sumFile = [to stringByAppendingString: @".sha256"];

  @synchronized (self)
    {
      part = to;
      partSize = size;
      partName = name;
    }
  if (stopped || !Run(@[ @"curl", @"-fsSL", @"--proto", @"=https", @"-o", to,
                         url ], nil, &task))
    {
      return nil;
    }
  BOOL ran = Run(@[ @"sha256sum", to ], sumFile, &task);
  NSString *got = [NSString stringWithContentsOfFile: sumFile
                                            encoding: NSUTF8StringEncoding
                                               error: NULL];
  [[NSFileManager defaultManager] removeItemAtPath: sumFile error: NULL];
  return ran && [got hasPrefix: sum] ? to : nil;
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
      NSString *member = [item objectForKey: @"member"];
      NSString *to = [folder stringByAppendingPathComponent: name];

      if ([self has: name])
        {
          continue;
        }
      NSString *got = [self fetch: [item objectForKey: @"url"]
                              sum: [item objectForKey: @"sha256"]
                             size: [[item objectForKey: @"size"] unsignedLongLongValue]
                             name: what];
      if (got == nil)
        {
          return [NSString stringWithFormat: @"The %@ could not be downloaded.", what];
        }
      if (member != nil)
        {
          NSString *out = [to stringByAppendingString: @".unpacked"];

          @synchronized (self)
            {
              part = nil;
              partName = what;
            }
          BOOL ok = !stopped
            && Run(@[ @"bsdtar", @"-xOf", got, member ], out, &task)
            && [files moveItemAtPath: out toPath: to error: NULL];
          [files removeItemAtPath: got error: NULL];
          if (!ok)
            {
              return [NSString stringWithFormat: @"The %@ could not be unpacked.", what];
            }
        }
      else if (![files moveItemAtPath: got toPath: to error: NULL])
        {
          return [NSString stringWithFormat: @"The %@ could not be saved.", what];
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
      report([NSString stringWithFormat: @"Unpacking the %@...", name], 1.0);
      return;
    }
  unsigned long long have = [[[NSFileManager defaultManager]
    fileAttributesAtPath: path traverseLink: YES] fileSize];
  report([NSString stringWithFormat: @"Downloading the %@...", name],
         (double)have / size);
}

- (void) start: (void (^)(NSString *, double))progress
          done: (void (^)(NSString *))done
{
  report = progress;
  finished = done;
  stopped = NO;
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
