/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueCollections.h"

#include <string.h>

static NSString * const Archive = @"https://archive.org";

/* No download or unpacked disk may be larger. */
static const long long Limit = 8LL << 30;

static NSArray *DiskKinds(void)
{
  return @[ @"iso", @"toast", @"cdr", @"bin", @"img", @"dsk", @"dmg",
            @"image", @"hfs", @"dc42" ];
}

/* Archives that are unpacked here, and those the guest has to expand. */
static NSArray *HostKinds(void)
{
  return @[ @"zip", @"7z", @"tar", @"gz", @"tgz" ];
}

static NSArray *GuestKinds(void)
{
  return @[ @"sit", @"sitx", @"hqx", @"sea", @"cpt" ];
}

static BOOL IsOneOf(NSString *name, NSArray *kinds)
{
  return [kinds containsObject: [[name pathExtension] lowercaseString]];
}

static NSString *Escaped(NSString *path)
{
  NSMutableCharacterSet *plain = [NSMutableCharacterSet
    characterSetWithCharactersInString: @"-._~/"];

  [plain addCharactersInString: @"abcdefghijklmnopqrstuvwxyz"
    @"ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"];
  return [path stringByAddingPercentEncodingWithAllowedCharacters: plain];
}

/* A name from outside, made safe to use as one file's name. */
static NSString *SafeName(NSString *name)
{
  NSMutableString *out = [NSMutableString stringWithString:
                           [name lastPathComponent]];

  for (NSString *bad in @[ @"/", @":", @"\n", @"\r" ])
    {
      [out replaceOccurrencesOfString: bad withString: @"-" options: 0
                                range: NSMakeRange(0, [out length])];
    }
  while ([out hasPrefix: @"."] || [out hasPrefix: @"-"])
    {
      [out deleteCharactersInRange: NSMakeRange(0, 1)];
    }
  if ([out length] > 120)
    {
      [out deleteCharactersInRange: NSMakeRange(0, [out length] - 120)];
    }
  return [out length] ? out : @"download";
}

static NSString *Megabytes(long long bytes)
{
  return [NSString stringWithFormat: bytes < 10000000 ? @"%.1f MB" : @"%.0f MB",
                   bytes / 1e6];
}

@implementation BlueCollections
{
  NSTask *task;
  NSString *writing;
  volatile BOOL stopped, fresh;
  NSString *folder;
}

- (instancetype) initWithFolder: (NSString *)where
{
  if ((self = [super init]))
    {
      folder = [where copy];
      [[NSFileManager defaultManager] createDirectoryAtPath: folder
        withIntermediateDirectories: YES attributes: nil error: NULL];
    }
  return self;
}

- (void) reload
{
  fresh = YES;
}

/* A list kept from before, unless it is to be fetched again. */
- (NSArray *) kept: (NSString *)name
{
  return fresh ? nil : [NSArray arrayWithContentsOfFile:
    [folder stringByAppendingPathComponent: name]];
}

/* The kept list even so: for when the web cannot be had. */
- (NSArray *) keep: (NSArray *)list as: (NSString *)name
{
  NSString *path = [folder stringByAppendingPathComponent: name];

  fresh = NO;
  if ([list count])
    {
      [list writeToFile: path atomically: YES];
      return list;
    }
  return [NSArray arrayWithContentsOfFile: path];
}

/* Runs "arguments" with its output in a new file at "out", ending it when
   that grows past the limit. */
- (BOOL) run: (NSArray *)arguments into: (NSString *)out
{
  NSFileManager *files = [NSFileManager defaultManager];

  if (stopped || ![files createFileAtPath: out contents: nil attributes: nil])
    {
      return NO;
    }
  NSTask *t = [[NSTask alloc] init];
  [t setLaunchPath: @"/usr/bin/env"];
  [t setArguments: arguments];
  [t setStandardOutput: [NSFileHandle fileHandleForWritingAtPath: out]];
  @synchronized (self)
    {
      task = t;
      writing = out;
    }
  [t launch];
  while ([t isRunning])
    {
      [NSThread sleepForTimeInterval: 0.2];
      if (stopped
          || (long long)[[files attributesOfItemAtPath: out error: NULL]
               fileSize] > Limit)
        {
          [t terminate];
          break;
        }
    }
  [t waitUntilExit];
  return !stopped && [t terminationStatus] == 0;
}

- (BOOL) fetch: (NSString *)url range: (NSString *)range into: (NSString *)out
{
  NSMutableArray *arguments = [NSMutableArray arrayWithObjects:
    @"curl", @"-fsSL", @"--proto", @"=https", @"--retry", @"3",
    @"--connect-timeout", @"20", @"--speed-limit", @"1000",
    @"--speed-time", @"60", @"-A", @"Blue", nil];

  if (range != nil)
    {
      [arguments addObjectsFromArray: @[ @"-r", range ]];
    }
  [arguments addObject: url];
  return [self run: arguments into: out];
}

- (id) json: (NSString *)url
{
  NSString *out = [NSTemporaryDirectory() stringByAppendingPathComponent:
    [[NSProcessInfo processInfo] globallyUniqueString]];
  id value = nil;

  if ([self fetch: url range: nil into: out])
    {
      NSData *data = [NSData dataWithContentsOfFile: out];

      value = data ? [NSJSONSerialization JSONObjectWithData: data options: 0
                                                      error: NULL] : nil;
    }
  [[NSFileManager defaultManager] removeItemAtPath: out error: NULL];
  return value;
}

/* The files of an upload; nil when it cannot be had without an account. */
- (NSArray *) metadata: (NSString *)identifier
{
  NSString *name = [NSString stringWithFormat: @"files-%@.plist",
                     SafeName(identifier)];
  NSArray *kept = [self kept: name];

  if (kept != nil)
    {
      return kept;
    }
  NSDictionary *all = [self json: [NSString stringWithFormat:
    @"%@/metadata/%@", Archive, Escaped(identifier)]];
  NSMutableArray *files = [NSMutableArray array];

  if ([all isKindOfClass: [NSDictionary class]]
      && ![[[all objectForKey: @"metadata"]
             objectForKey: @"access-restricted-item"] description].boolValue)
    {
      for (NSDictionary *file in [all objectForKey: @"files"])
        {
          NSMutableDictionary *entry = [NSMutableDictionary dictionary];

          for (NSString *k in @[ @"name", @"size", @"md5", @"source" ])
            {
              if ([[file objectForKey: k] isKindOfClass: [NSString class]])
                {
                  [entry setObject: [file objectForKey: k] forKey: k];
                }
            }
          [files addObject: entry];
        }
    }
  return [self keep: files as: name];
}

static NSMutableDictionary *FileItem(NSString *identifier, NSDictionary *file)
{
  NSString *name = [file objectForKey: @"name"];
  long long size = [[file objectForKey: @"size"] longLongValue];

  return [NSMutableDictionary dictionaryWithDictionary: @{
    @"type": @"file", @"ia": identifier, @"file": name, @"title": name,
    @"category": Megabytes(size),
    @"size": [NSString stringWithFormat: @"%lld", size],
    @"md5": [file objectForKey: @"md5"] ?: @"" }];
}

/* What a file of an upload can be offered as. */
static BOOL Offered(NSDictionary *file)
{
  NSString *name = [file objectForKey: @"name"];

  return name != nil && [[file objectForKey: @"source"]
                          isEqual: @"original"]
    && (IsOneOf(name, DiskKinds()) || IsOneOf(name, HostKinds())
        || IsOneOf(name, GuestKinds()));
}

/* Runs "work" on a thread of its own, then "done" with its result here. */
- (void) perform: (id (^)(void))work done: (void (^)(id))done
{
  stopped = NO;
  [NSThread detachNewThreadSelector: @selector(work:) toTarget: self
                         withObject: @[ [work copy], [done copy] ]];
}

- (void) work: (NSArray *)pair
{
  @autoreleasepool
    {
      id (^work)(void) = [pair objectAtIndex: 0];
      id result = work() ?: [NSNull null];

      [self performSelectorOnMainThread: @selector(worked:)
        withObject: @[ [pair objectAtIndex: 1], result ] waitUntilDone: NO];
    }
}

- (void) worked: (NSArray *)pair
{
  void (^done)(id) = [pair objectAtIndex: 0];
  id result = [pair objectAtIndex: 1];

  done(result == [NSNull null] ? nil : result);
}

/* The library notes in an item which disk it became. */
static NSMutableArray *Mutable(NSArray *list)
{
  NSMutableArray *items = [NSMutableArray array];

  for (NSDictionary *item in list)
    {
      [items addObject: [NSMutableDictionary dictionaryWithDictionary: item]];
    }
  return items;
}

- (void) list: (int)collection
         done: (void (^)(NSArray *, NSString *))done
{
  NSString *query = collection == BlueGarden
    ? @"collection%3AMacintosh_Garden_Collection"
    : @"collection%3Acdbbsarchive%20AND%20(macintosh%20OR%20%22mac%20os%22"
      @"%20OR%20toast)";

  NSString *name = [NSString stringWithFormat: @"list%d.plist", collection];

  [self perform: ^id {
      NSArray *kept = [self kept: name];

      if (kept != nil)
        {
          return Mutable(kept);
        }
      NSDictionary *found = [self json: [NSString stringWithFormat:
        @"%@/services/search/v1/scrape?q=%@&fields=identifier,title,item_size"
        @"&count=1000", Archive, query]];
      NSMutableArray *items = [NSMutableArray array];

      for (NSDictionary *e in [found objectForKey: @"items"])
        {
          NSString *identifier = [e objectForKey: @"identifier"];
          NSString *title = [[e objectForKey: @"title"] description];

          if (identifier == nil)
            {
              continue;
            }
          if ([[title pathExtension] isEqualToString: @"iso"])
            {
              title = [title stringByDeletingPathExtension];
            }
          [items addObject: [NSMutableDictionary dictionaryWithDictionary: @{
            @"type": collection == BlueGarden ? @"set" : @"item",
            @"ia": identifier, @"title": title ?: identifier,
            @"category": Megabytes([[e objectForKey: @"item_size"]
                                     longLongValue]) }]];
        }
      [items sortUsingDescriptors: @[ [NSSortDescriptor
        sortDescriptorWithKey: @"title" ascending: YES
                     selector: @selector(caseInsensitiveCompare:)] ]];
      NSArray *list = [self keep: items as: name];
      return list ? Mutable(list) : nil;
    }
    done: ^(id items) {
      done(items, items ? nil : @"archive.org could not be reached.");
    }];
}

- (void) filesOf: (NSDictionary *)set
            done: (void (^)(NSArray *, NSString *))done
{
  NSString *identifier = [set objectForKey: @"ia"];

  [self perform: ^id {
      NSArray *files = [self metadata: identifier];
      NSMutableArray *items = [NSMutableArray array];

      for (NSDictionary *file in files)
        {
          if (Offered(file))
            {
              [items addObject: FileItem(identifier, file)];
            }
        }
      return files ? items : nil;
    }
    done: ^(id items) {
      done(items, items ? nil : @"That collection could not be listed.");
    }];
}

- (void) look: (NSMutableDictionary *)item
         done: (void (^)(NSString *))done
{
  [self perform: ^id {
      /* An upload is offered as the largest disk or archive in it, a disk
         before an archive since it need not be fetched whole. */
      if ([[item objectForKey: @"type"] isEqualToString: @"item"]
          && [item objectForKey: @"file"] == nil)
        {
          NSString *identifier = [item objectForKey: @"ia"];
          NSDictionary *best = nil;
          BOOL bestDisk = NO;

          for (NSDictionary *file in [self metadata: identifier])
            {
              BOOL disk = IsOneOf([file objectForKey: @"name"], DiskKinds());

              if (Offered(file)
                  && (best == nil || (disk && !bestDisk)
                      || (disk == bestDisk
                          && [[file objectForKey: @"size"] longLongValue]
                               > [[best objectForKey: @"size"]
                                   longLongValue])))
                {
                  best = file;
                  bestDisk = disk;
                }
            }
          if (best == nil)
            {
              return @"It holds nothing that can be used here.";
            }
          NSDictionary *found = FileItem(identifier, best);
          for (NSString *k in @[ @"file", @"size", @"md5" ])
            {
              [item setObject: [found objectForKey: k] forKey: k];
            }
        }
      NSString *name = [item objectForKey: @"file"];

      [item setObject: [NSString stringWithFormat: @"%@/download/%@/%@",
                         Archive, Escaped([item objectForKey: @"ia"]),
                         Escaped(name)]
               forKey: @"url"];
      [item setObject: @(!IsOneOf(name, DiskKinds())) forKey: @"whole"];
      /* Names the cache by where it is from, so that no two collide. */
      [item setObject: [NSString stringWithFormat: @"%@-%@",
          SafeName([NSString stringWithFormat: @"%@ %@",
                     [item objectForKey: @"ia"], [name lastPathComponent]]),
          [item objectForKey: @"size"]]
               forKey: @"cache"];
      return nil;
    }
    done: done];
}

static uint32_t Big(const uint8_t *p)
{
  return ((uint32_t)p[0] << 24) | (p[1] << 16) | (p[2] << 8) | p[3];
}

/* Whether an HFS volume or a partitioned disk starts at "p". */
static BOOL Volume(const uint8_t *p, NSUInteger length)
{
  if (length < 1026)
    {
      return NO;
    }
  return memcmp(p, "ER", 2) == 0 || memcmp(p + 512, "PM", 2) == 0
    || memcmp(p + 1024, "BD", 2) == 0 || memcmp(p + 1024, "H+", 2) == 0
    || memcmp(p + 1024, "HX", 2) == 0
    || (p[1024] == 0xd2 && p[1025] == 0xd7);
}

/* Fills in how a disk image is laid out, from its first 40 KB.  NO when it
   holds nothing the guest is known to read. */
static BOOL Layout(NSData *head, long long size, NSMutableDictionary *disk)
{
  const uint8_t *p = [head bytes];
  NSUInteger n = [head length];
  static const uint8_t sync[12] = { 0, 255, 255, 255, 255, 255, 255, 255,
                                    255, 255, 255, 0 };

  if (n >= 16 + 2048 && memcmp(p, sync, 12) == 0)
    {
      [disk setObject: @"2352" forKey: @"sector"];
      return Volume(p + 16, n - 16)
        || (n > 16 * 2352 + 22 && memcmp(p + 16 * 2352 + 17, "CD001", 5) == 0);
    }
  if (n >= 84 + 1026 && p[0] < 64 && p[82] == 1 && p[83] == 0
      && 84 + (long long)Big(p + 64) <= size && Volume(p + 84, n - 84))
    {
      [disk setObject: @"84" forKey: @"offset"];
      [disk setObject: [NSString stringWithFormat: @"%u", Big(p + 64)]
               forKey: @"length"];
      return YES;
    }
  if (n >= 128 + 1026 && p[0] == 0 && p[1] > 0 && p[1] < 64 && p[74] == 0
      && 128 + (long long)Big(p + 83) <= size && Volume(p + 128, n - 128))
    {
      [disk setObject: @"128" forKey: @"offset"];
      [disk setObject: [NSString stringWithFormat: @"%u", Big(p + 83)]
               forKey: @"length"];
      return YES;
    }
  return Volume(p, n)
    || (n > 32774 && memcmp(p + 32769, "CD001", 5) == 0);
}

/* Makes a file that is here into a disk cache with every piece present. */
static NSDictionary *Local(NSString *image, NSString *title, NSString *name,
                           NSString *url, NSString *caches)
{
  NSFileManager *files = [NSFileManager defaultManager];
  long long size = [[files attributesOfItemAtPath: image error: NULL] fileSize];
  NSString *cache = [NSString stringWithFormat: @"%@-%lld", name, size];
  NSString *path = [caches stringByAppendingPathComponent: cache];
  NSMutableDictionary *disk = [NSMutableDictionary dictionaryWithDictionary: @{
    @"title": title, @"cache": cache, @"url": url,
    @"size": [NSString stringWithFormat: @"%lld", size] }];
  NSFileHandle *f = [NSFileHandle fileHandleForReadingAtPath: image];
  NSData *head = [f readDataOfLength: 40960];

  [f closeFile];
  if (size <= 0 || !Layout(head, size, disk))
    {
      return nil;
    }
  /* 131072 is the piece size BlueMedia reads these with. */
  NSMutableData *map = [NSMutableData dataWithLength:
                         (NSUInteger)((size + 131071) / 131072)];
  memset([map mutableBytes], 1, [map length]);
  [files removeItemAtPath: [path stringByAppendingPathExtension: @"data"]
                    error: NULL];
  if (![files moveItemAtPath: image
                      toPath: [path stringByAppendingPathExtension: @"data"]
                       error: NULL]
      || ![map writeToFile: [path stringByAppendingPathExtension: @"map"]
                atomically: YES])
    {
      return nil;
    }
  return disk;
}

/* The disk images inside a downloaded archive, each unpacked to a file named
   here: no path from the archive is ever written to. */
- (NSArray *) unpack: (NSString *)archive item: (NSDictionary *)item
              caches: (NSString *)caches in: (NSString *)work
{
  NSString *list = [work stringByAppendingPathComponent: @"list"];
  NSMutableArray *disks = [NSMutableArray array];

  if (![self run: @[ @"bsdtar", @"-tf", archive ] into: list])
    {
      return disks;
    }
  NSString *names = [NSString stringWithContentsOfFile: list
    encoding: NSUTF8StringEncoding error: NULL];
  NSUInteger n = 0;

  for (NSString *entry in [names componentsSeparatedByString: @"\n"])
    {
      if (!IsOneOf(entry, DiskKinds()) || [entry hasPrefix: @"__MACOSX/"]
          || [[entry lastPathComponent] hasPrefix: @"._"] || n == 6)
        {
          continue;
        }
      /* bsdtar takes what it is given as a pattern. */
      NSMutableString *pattern = [NSMutableString stringWithString: entry];
      for (NSString *c in @[ @"\\", @"*", @"?", @"[" ])
        {
          [pattern replaceOccurrencesOfString: c
            withString: [@"\\" stringByAppendingString: c] options: 0
            range: NSMakeRange(0, [pattern length])];
        }
      NSString *out = [work stringByAppendingPathComponent:
        [NSString stringWithFormat: @"disk%lu", (unsigned long)n++]];

      if ([self run: @[ @"bsdtar", @"-xOf", archive, @"--", pattern ]
               into: out])
        {
          NSDictionary *disk = Local(out, [entry lastPathComponent],
            SafeName([NSString stringWithFormat: @"%@ %@",
              [item objectForKey: @"ia"], [entry lastPathComponent]]),
            [item objectForKey: @"url"], caches);

          if (disk != nil)
            {
              [disks addObject: disk];
            }
        }
    }
  return disks;
}

- (BOOL) checksum: (NSString *)file is: (NSString *)md5 in: (NSString *)work
{
  NSString *out = [work stringByAppendingPathComponent: @"md5"];

  if (![md5 length])
    {
      return YES;
    }
  return [self run: @[ @"md5sum", file ] into: out]
    && [[NSString stringWithContentsOfFile: out
          encoding: NSUTF8StringEncoding error: NULL] hasPrefix: md5];
}

/* A disk description's "key value" lines. */
static NSMutableDictionary *Description(NSString *path)
{
  NSString *text = [NSString stringWithContentsOfFile: path
    encoding: NSUTF8StringEncoding error: NULL];
  NSMutableDictionary *keys = [NSMutableDictionary dictionary];

  for (NSString *line in [text componentsSeparatedByString: @"\n"])
    {
      NSRange space = [line rangeOfString: @" "];

      if (space.location != NSNotFound)
        {
          [keys setObject: [line substringFromIndex: NSMaxRange(space)]
                   forKey: [line substringToIndex: space.location]];
        }
    }
  return text ? keys : nil;
}

- (NSDictionary *) kept: (NSDictionary *)item
                 caches: (NSString *)caches
                 shared: (NSString *)shared
{
  NSFileManager *files = [NSFileManager defaultManager];
  NSString *url = [item objectForKey: @"url"];
  NSMutableArray *disks = [NSMutableArray array];

  for (NSString *file in [files directoryContentsAtPath: caches])
    {
      NSString *path = [caches stringByAppendingPathComponent: file];
      NSMutableDictionary *disk = [[file pathExtension]
        isEqualToString: @"disk"] ? Description(path) : nil;

      if ([[disk objectForKey: @"url"] isEqualToString: url]
          && [files fileExistsAtPath: [[path stringByDeletingPathExtension]
               stringByAppendingPathExtension: @"data"]])
        {
          /* BlueMedia's -insert: wants the cache's name, not its path. */
          [disk setObject: [[file stringByDeletingPathExtension] copy]
                   forKey: @"cache"];
          [disk setObject: [item objectForKey: @"title"] forKey: @"title"];
          [disks addObject: disk];
        }
    }
  if ([disks count])
    {
      return @{ @"disks": disks, @"note": @"" };
    }
  NSString *name = SafeName([item objectForKey: @"file"]);
  NSDictionary *there = [files attributesOfItemAtPath:
    [shared stringByAppendingPathComponent: name] error: NULL];

  if ([[item objectForKey: @"whole"] boolValue] && there != nil
      && (long long)[there fileSize]
           == [[item objectForKey: @"size"] longLongValue])
    {
      return @{ @"disks": @[], @"note": [NSString stringWithFormat:
                  @"In the shared folder: %@", name] };
    }
  return nil;
}

- (void) disks: (NSMutableDictionary *)item
        caches: (NSString *)caches
        shared: (NSString *)shared
          done: (void (^)(NSArray *, NSString *, NSString *))done
{
  [self perform: ^id {
      NSFileManager *files = [NSFileManager defaultManager];
      NSString *work = [caches stringByAppendingPathComponent:
        [@"work-" stringByAppendingString:
          [[NSProcessInfo processInfo] globallyUniqueString]]];
      NSString *name = SafeName([item objectForKey: @"file"]);
      NSString *got = [work stringByAppendingPathComponent: name];
      NSDictionary *result = nil;

      [files createDirectoryAtPath: work withIntermediateDirectories: YES
                        attributes: nil error: NULL];
      if (![[item objectForKey: @"whole"] boolValue])
        {
          NSMutableDictionary *disk = [NSMutableDictionary
            dictionaryWithDictionary: item];
          BOOL known = [self fetch: [item objectForKey: @"url"]
                             range: @"0-40959" into: got]
            && Layout([NSData dataWithContentsOfFile: got],
                      [[item objectForKey: @"size"] longLongValue], disk);

          /* The guest gets a try at what is not known. */
          result = @{ @"disks": @[ disk ], @"note": known ? @""
            : @"It may not be a disk this environment can read." };
        }
      else if (![self fetch: [item objectForKey: @"url"] range: nil into: got]
               || ![self checksum: got is: [item objectForKey: @"md5"]
                               in: work])
        {
          result = @{ @"error": stopped ? @"Stopped."
                                        : @"The download failed." };
        }
      else
        {
          NSArray *disks = IsOneOf(name, HostKinds())
            ? [self unpack: got item: item caches: caches in: work] : @[];

          if ([disks count])
            {
              result = @{ @"disks": disks, @"note": @"" };
            }
          else
            {
              [files removeItemAtPath:
                       [shared stringByAppendingPathComponent: name]
                                error: NULL];
              result = [files moveItemAtPath: got
                toPath: [shared stringByAppendingPathComponent: name]
                 error: NULL]
                ? @{ @"disks": @[], @"note": [NSString stringWithFormat:
                       @"In the shared folder: %@",
                       name] }
                : @{ @"error": @"It could not be put in the shared folder." };
            }
        }
      [files removeItemAtPath: work error: NULL];
      return result;
    }
    done: ^(NSDictionary *result) {
      done([result objectForKey: @"disks"], [result objectForKey: @"note"],
           [result objectForKey: @"error"]);
    }];
}

- (long long) received
{
  NSString *path;

  @synchronized (self)
    {
      path = writing;
    }
  return [[[NSFileManager defaultManager] attributesOfItemAtPath: path
                                                           error: NULL]
           fileSize];
}

- (void) stop
{
  stopped = YES;
}

@end
