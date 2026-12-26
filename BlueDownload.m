/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import "BlueDownload.h"

/* Where Infinite Mac keeps them, pinned to what Blue was tried with. */
static NSString * const RomURL = @"https://raw.githubusercontent.com/mihaip/"
  @"infinite-mac/176bc6cf402a937a32606e3d37883fcfe68fde34/src/Data/New-World.rom";
static NSString * const RomSum =
  @"18da89e42c7cb68bffe0ec8e404ddd6b2527947d8d5fb6f694a49b2d4a89d2bd";
static const unsigned long long RomSize = 1945746;

static NSString * const DiskURL = @"https://github.com/mihaip/infinite-mac/"
  @"releases/download/mac-os-disk-images-2025-11-30/Mac.OS.9.0.4.HD.dsk.zip";
static NSString * const DiskSum =
  @"b9e141c1a9bf5794831c411c8dd2b9d27eedd4bfa3a6d2ece1cac5a803aff7e4";
static const unsigned long long DiskSize = 74324313;
static NSString * const DiskMember = @"Mac OS 9.0.4 HD.dsk";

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
  NSTask *task;
  NSTimer *timer;
  NSString *part;
  unsigned long long partSize;
  NSString *partName;
  BOOL stopped;
  void (^report)(NSString *, double);
  void (^finished)(NSString *);
}

- (instancetype) initWithFolder: (NSString *)path
{
  if ((self = [super init]))
    {
      folder = path;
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
  return ![self has: @"Mac OS ROM"] || ![self has: @"Mac OS.dsk"];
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
  NSString *rom = [folder stringByAppendingPathComponent: @"Mac OS ROM"];
  NSString *disk = [folder stringByAppendingPathComponent: @"Mac OS.dsk"];

  [files createDirectoryAtPath: folder withIntermediateDirectories: YES
                    attributes: nil error: NULL];
  if (![self has: @"Mac OS ROM"])
    {
      NSString *got = [self fetch: RomURL sum: RomSum size: RomSize
                             name: @"Mac OS ROM"];

      if (got == nil || ![files moveItemAtPath: got toPath: rom error: NULL])
        {
          return @"The Mac OS ROM could not be downloaded.";
        }
    }
  if (![self has: @"Mac OS.dsk"])
    {
      NSString *zip = [self fetch: DiskURL sum: DiskSum size: DiskSize
                             name: @"Mac OS disk"];
      NSString *out = [disk stringByAppendingString: @".unpacked"];

      @synchronized (self)
        {
          part = nil;
        }
      if (zip == nil)
        {
          return @"The Mac OS disk could not be downloaded.";
        }
      BOOL ok = !stopped
        && Run(@[ @"bsdtar", @"-xOf", zip, DiskMember ], out, &task)
        && [files moveItemAtPath: out toPath: disk error: NULL];
      [files removeItemAtPath: zip error: NULL];
      if (!ok)
        {
          return @"The Mac OS disk could not be unpacked.";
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
      report(@"Unpacking the Mac OS disk...", 1.0);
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
