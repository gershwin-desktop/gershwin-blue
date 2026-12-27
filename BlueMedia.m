/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueMedia.h"

#include "BlueDisk.h"

NSString * const BlueInfiniteHDDefault = @"BlueInfiniteHD";

static NSString * const Site = @"https://infinitemac.org";
static const int DriveCount = 7;

static NSData *Fetch(NSString *url)
{
  NSTask *task = [[NSTask alloc] init];
  NSPipe *pipe = [NSPipe pipe];

  [task setLaunchPath: @"/usr/bin/env"];
  [task setArguments: @[ @"curl", @"-fsSL", @"--compressed", @"--proto",
                         @"=https", @"--max-time", @"60", @"-A", @"Blue",
                         url ]];
  [task setStandardOutput: pipe];
  [task launch];
  NSData *data = [[pipe fileHandleForReading] readDataToEndOfFile];
  [task waitUntilExit];
  return [task terminationStatus] == 0 ? data : nil;
}

static NSString *FetchText(NSString *url)
{
  NSData *data = Fetch(url);

  return data ? [[NSString alloc] initWithData: data
                                      encoding: NSUTF8StringEncoding] : nil;
}

/* The first match of "pattern", or of its first group. */
static NSString *Match(NSString *text, NSString *pattern)
{
  NSRegularExpression *expression = [NSRegularExpression
    regularExpressionWithPattern: pattern options: 0 error: NULL];
  NSTextCheckingResult *found = [expression
    firstMatchInString: text options: 0 range: NSMakeRange(0, [text length])];

  if (found == nil)
    {
      return nil;
    }
  return [text substringWithRange:
    [found rangeAtIndex: [found numberOfRanges] > 1 ? 1 : 0]];
}

/* The site's lists are values written out in its scripts.  This reads one:
   objects, arrays, strings in any quotes, numbers and !0 or !1. */
typedef struct
{
  const unichar *c;
  NSUInteger at, length;
  BOOL bad;
} Script;

static unichar Next(Script *s)
{
  return s->at < s->length ? s->c[s->at] : 0;
}

static NSString *Quoted(Script *s)
{
  unichar quote = s->c[s->at++];
  NSMutableString *out = [NSMutableString string];

  while (s->at < s->length && s->c[s->at] != quote)
    {
      unichar ch = s->c[s->at++];

      if (ch == '\\' && s->at < s->length)
        {
          ch = s->c[s->at++];
          if (ch == 'n')
            {
              ch = '\n';
            }
          else if (ch == 'u' && s->at + 4 <= s->length)
            {
              NSString *hex = [NSString stringWithCharacters: s->c + s->at
                                                      length: 4];
              ch = (unichar)strtoul([hex UTF8String], NULL, 16);
              s->at += 4;
            }
        }
      [out appendFormat: @"%C", ch];
    }
  s->at++;
  return out;
}

static NSString *Word(Script *s)
{
  NSUInteger from = s->at;

  while (s->at < s->length && (isalnum(s->c[s->at]) || s->c[s->at] == '.'
                               || s->c[s->at] == '_' || s->c[s->at] == '-'
                               || s->c[s->at] == '!' || s->c[s->at] == '+'))
    {
      s->at++;
    }
  s->bad = s->bad || s->at == from;
  return [NSString stringWithCharacters: s->c + from length: s->at - from];
}

static id Value(Script *s, int depth)
{
  unichar ch = Next(s);

  if (depth > 8)
    {
      s->bad = YES;
      return @"";
    }
  if (ch == '"' || ch == '\'' || ch == '`')
    {
      return Quoted(s);
    }
  if (ch == '{' || ch == '[')
    {
      unichar end = ch == '{' ? '}' : ']';
      NSMutableDictionary *d = [NSMutableDictionary dictionary];
      NSMutableArray *a = [NSMutableArray array];

      s->at++;
      while (!s->bad && Next(s) != end)
        {
          if (end == ']')
            {
              [a addObject: Value(s, depth + 1)];
            }
          else
            {
              NSString *key = (Next(s) == '"' || Next(s) == '\''
                               || Next(s) == '`') ? Quoted(s) : Word(s);

              if (Next(s) != ':')
                {
                  s->bad = YES;
                  break;
                }
              s->at++;
              [d setObject: Value(s, depth + 1) forKey: key];
            }
          if (Next(s) == ',')
            {
              s->at++;
            }
          else if (Next(s) != end)
            {
              s->bad = YES;
            }
        }
      s->at++;
      return end == ']' ? (id)a : (id)d;
    }

  NSString *word = Word(s);

  if ([word isEqualToString: @"!0"] || [word isEqualToString: @"!1"])
    {
      return [NSNumber numberWithBool: [word isEqualToString: @"!0"]];
    }
  return [NSNumber numberWithDouble: [word doubleValue]];
}

/* What Blue can put into a drive of the list in "script", or nil. */
static NSArray *Catalog(NSString *script)
{
  NSString *start = Match(script, @"=(\\{\"[^\"{}]+/[^\"{}]+\":\\{name:)");

  if (start == nil)
    {
      return nil;
    }

  NSUInteger from = [script rangeOfString: start].location;
  NSUInteger length = [script length] - from;
  unichar *c = malloc(length * sizeof(unichar));

  [script getCharacters: c range: NSMakeRange(from, length)];
  Script s = { c, 0, length, NO };
  NSDictionary *all = Value(&s, 0);
  free(c);
  if (s.bad)
    {
      return nil;
    }

  NSMutableArray *items = [NSMutableArray array];

  for (NSString *path in [[all allKeys]
                           sortedArrayUsingSelector: @selector(compare:)])
    {
      NSDictionary *e = [all objectForKey: path];
      NSString *platform = [e objectForKey: @"platform"];
      NSString *url = [e objectForKey: @"srcUrl"];
      NSString *kind = [[e objectForKey: @"srcExtension"] lowercaseString];

      if (url == nil || [e objectForKey: @"fileSize"] == nil
          || (platform && ![platform isEqualToString: @"Macintosh"])
          /* Flux images and archives are not disks. */
          || [@[ @".moof", @".zip", @".sit", @".7z", @".hqx" ]
               containsObject: kind])
        {
          continue;
        }

      NSMutableDictionary *item = [NSMutableDictionary dictionary];

      /* Slashes in names are written with a look-alike, which fonts lack. */
      [item setObject: [[path lastPathComponent]
                         stringByReplacingOccurrencesOfString: @"\u29f8"
                                                   withString: @"/"]
               forKey: @"title"];
      [item setObject: [[path stringByDeletingLastPathComponent]
                         stringByReplacingOccurrencesOfString: @"\u29f8"
                                                   withString: @"/"]
               forKey: @"category"];
      [item setObject: url forKey: @"url"];
      [item setObject: [NSString stringWithFormat: @"%lld",
                         [[e objectForKey: @"fileSize"] longLongValue]]
               forKey: @"size"];
      if ([[e objectForKey: @"mode"] isEqual: @"MODE1/2352"])
        {
          [item setObject: @"2352" forKey: @"sector"];
        }
      for (NSArray *k in @[ @[ @"dataOffset", @"offset" ],
                            @[ @"dataSize", @"length" ] ])
        {
          NSNumber *n = [e objectForKey: [k objectAtIndex: 0]];

          if (n != nil)
            {
              [item setObject: [NSString stringWithFormat: @"%lld",
                                 [n longLongValue]]
                       forKey: [k objectAtIndex: 1]];
            }
        }
      /* A DiskCopy 4.2 image of a floppy: a header, the disk, then tags. */
      long long size = [[item objectForKey: @"size"] longLongValue];
      if (size == 419284 || size == 838484)
        {
          [item setObject: @"84" forKey: @"offset"];
          [item setObject: size == 419284 ? @"409600" : @"819200"
                   forKey: @"length"];
        }
      [items addObject: item];
    }
  return items;
}

/* The address of the site's main script, and its text. */
static NSString *MainScript(NSString **base)
{
  NSString *page = FetchText(Site);
  NSString *path = page ? Match(page, @"/assets/[0-9]+/main-[A-Za-z0-9_-]+\\.js")
                        : nil;

  if (path == nil)
    {
      return nil;
    }
  *base = [Site stringByAppendingString:
            [path stringByDeletingLastPathComponent]];
  return FetchText([Site stringByAppendingString: path]);
}

@implementation BlueMedia
{
  NSString *folder;
  BOOL mfs, refresh;
}

@synthesize infiniteHD, driveCount;

/* What its files are called, so that two library disks do not mix. */
- (NSString *) libraryName
{
  return [infiniteHD stringByReplacingOccurrencesOfString: @" "
                                               withString: @""];
}

- (NSString *) path: (NSString *)name
{
  return [folder stringByAppendingPathComponent: name];
}

- (instancetype) initWithFolder: (NSString *)backend readsMFS: (BOOL)reads
{
  if ((self = [super init]))
    {
      mfs = reads;
      driveCount = DriveCount;
      infiniteHD = @"Infinite HD";
      folder = [backend stringByAppendingPathComponent: @"media"];
      [[NSFileManager defaultManager]
        createDirectoryAtPath: [self path: @"cache"]
        withIntermediateDirectories: YES attributes: nil error: NULL];
      for (NSString *drive in [self drives])
        {
          [[NSFileManager defaultManager] removeItemAtPath: drive error: NULL];
        }
    }
  return self;
}

- (NSString *) caches
{
  return [self path: @"cache"];
}

- (NSArray *) drives
{
  NSMutableArray *drives = [NSMutableArray array];

  for (int i = 1; i <= driveCount; i++)
    {
      [drives addObject:
        [self path: [NSString stringWithFormat: @"drive%d.blueslot", i]]];
    }
  return drives;
}

/* The drive whose disk keeps its pieces in "cache", which names it. */
- (NSString *) driveCaching: (NSString *)cache
{
  NSString *line = [NSString stringWithFormat: @"cache %@\n",
    [self path: [@"cache" stringByAppendingPathComponent: cache]]];

  for (NSString *drive in [self drives])
    {
      NSString *in = [NSString stringWithContentsOfFile: drive
        encoding: NSUTF8StringEncoding error: NULL];

      if (in != nil && [in rangeOfString: line].location != NSNotFound)
        {
          return drive;
        }
    }
  return nil;
}

static NSString *CacheName(NSDictionary *item)
{
  /* An item from another collection names its own. */
  if ([item objectForKey: @"cache"])
    {
      return [item objectForKey: @"cache"];
    }
  if ([item objectForKey: @"type"])
    {
      return nil;
    }
  return [NSString stringWithFormat: @"%@-%@",
    [[item objectForKey: @"title"]
      stringByReplacingOccurrencesOfString: @"/" withString: @"-"],
    [item objectForKey: @"size"]];
}

- (NSString *) driveHolding: (NSDictionary *)item
{
  NSString *cache = item ? CacheName(item) : [self libraryName];

  return cache ? [self driveCaching: cache] : nil;
}

/* Saves fetching again what an earlier version of the library disk has. */
- (void) reuse: (NSString *)description
{
  NSString *cache = [self path: @"cache"];
  NSString *start = [[self libraryName] stringByAppendingString: @" old "];
  BlueDisk *disk = BlueDiskOpen([description fileSystemRepresentation]);

  if (disk == NULL)
    {
      return;
    }
  for (NSString *file in [[NSFileManager defaultManager]
                           directoryContentsAtPath: cache])
    {
      if ([file hasPrefix: start]
          && [[file pathExtension] isEqualToString: @"data"])
        {
          BlueDiskReuse(disk, [[cache stringByAppendingPathComponent:
            [file stringByDeletingPathExtension]] fileSystemRepresentation]);
        }
    }
  BlueDiskClose(disk);
}

/* Writes "keys" to an empty drive, which is what inserts a disk. */
- (NSString *) insertKeys: (NSDictionary *)keys description: (NSString *)description
{
  NSMutableString *text = [NSMutableString string];
  NSString *empty = nil;

  for (NSString *key in keys)
    {
      [text appendFormat: @"%@ %@\n", key, [keys objectForKey: key]];
    }
  for (NSString *drive in [self drives])
    {
      if (![[NSFileManager defaultManager] fileExistsAtPath: drive])
        {
          empty = drive;
          break;
        }
    }
  if (empty == nil)
    {
      return @"Every drive has a disk in it. Eject one first.";
    }
  if (description != nil)
    {
      [text writeToFile: description atomically: YES
               encoding: NSUTF8StringEncoding error: NULL];
    }
  if ([[keys objectForKey: @"kind"] isEqualToString: @"chunks"])
    {
      [self reuse: description];
    }
  if (![text writeToFile: empty atomically: YES
                encoding: NSUTF8StringEncoding error: NULL])
    {
      return @"Blue could not write the drive's file.";
    }
  return nil;
}

- (NSString *) fill: (NSDictionary *)keys
{
  /* Kept beside the cache, so that the rest can be downloaded later. */
  return [self insertKeys: keys
              description: [[keys objectForKey: @"cache"]
                             stringByAppendingPathExtension: @"disk"]];
}

- (NSString *) insertImage: (NSDictionary *)keys
{
  /* The drive's file is one line per key. */
  if ([[keys objectForKey: @"url"] rangeOfString: @"\n"].location != NSNotFound)
    {
      return @"Its name has a line break in it.";
    }
  return [self insertKeys: keys description: nil];
}

- (NSString *) driveHoldingImage: (NSString *)path
{
  NSString *line = [NSString stringWithFormat: @"url %@\n", path];

  for (NSString *drive in [self drives])
    {
      NSString *in = [NSString stringWithContentsOfFile: drive
        encoding: NSUTF8StringEncoding error: NULL];

      if (in != nil && [in rangeOfString: line].location != NSNotFound)
        {
          return drive;
        }
    }
  return nil;
}

- (BOOL) readsMFS
{
  return mfs;
}

- (NSString *) insert: (NSDictionary *)item
{
  NSString *url = [item objectForKey: @"url"];
  NSString *size = [item objectForKey: @"size"];
  BOOL hosted = [url hasPrefix: @"r2://"];
  NSString *cache = CacheName(item);
  NSMutableDictionary *keys = [NSMutableDictionary dictionaryWithDictionary: @{
    @"kind": hosted ? @"pieces" : @"ranges", @"size": size,
    @"chunksize": @"131072",
    @"cache": [self path: [@"cache" stringByAppendingPathComponent: cache]] }];

  if (hosted)
    {
      /* Only the site itself has these; its address for them names them. */
      NSData *spec = [[NSString stringWithFormat:
        @"{\"srcUrl\":\"%@\",\"totalSize\":%@}", url, size]
          dataUsingEncoding: NSUTF8StringEncoding];

      url = [NSString stringWithFormat: @"%@/CD-ROM/%@", Site,
              [spec base64EncodedStringWithOptions: 0]];
    }
  if ([self driveHolding: item] != nil)
    {
      return @"That disk is already in a drive.";
    }
  [keys setObject: url forKey: @"url"];
  for (NSString *k in @[ @"sector", @"offset", @"length", @"md5" ])
    {
      if ([item objectForKey: k])
        {
          [keys setObject: [item objectForKey: k] forKey: k];
        }
    }
  return [self fill: keys];
}

/* Runs on a background thread. */
- (NSDictionary *) readCatalog
{
  NSString *stored = [self path: @"catalog.plist"];
  NSArray *items = [NSArray arrayWithContentsOfFile: stored];

  if (items && !refresh)
    {
      return @{ @"items": items };
    }

  NSString *base = nil;
  NSString *script = MainScript(&base);
  NSArray *fresh = script ? Catalog(script) : nil;

  if ([fresh count])
    {
      [fresh writeToFile: stored atomically: YES];
      return @{ @"items": fresh };
    }
  if (items)
    {
      return @{ @"items": items };
    }
  return @{ @"error": script
    ? @"Infinite Mac has changed how it lists its CDs."
    : @"Infinite Mac could not be reached." };
}

/* The software library disk.  When the site makes the disk anew, its old
   pieces there go away, so the disk starts anew here too.  The old cache is
   set aside, not deleted, and gives the new one what has not changed. */
- (NSString *) readInfiniteHD
{
  NSFileManager *files = [NSFileManager defaultManager];
  NSString *name = [self libraryName];
  NSString *manifest = [self path:
    [name stringByAppendingPathExtension: @"chunks"]];
  NSString *sizeFile = [self path:
    [name stringByAppendingPathExtension: @"size"]];
  NSString *cache = [self path:
    [@"cache" stringByAppendingPathComponent: name]];
  NSString *old = [NSString stringWithContentsOfFile: manifest
    encoding: NSUTF8StringEncoding error: NULL];

  if ([self driveHolding: nil] != nil)
    {
      return nil;
    }

  /* What is here is used without asking the site, until a piece of it has
     turned out to be gone from there. */
  NSString *stale = [cache stringByAppendingString: @".stale"];

  if (old != nil && [files fileExistsAtPath: sizeFile]
      && ![files fileExistsAtPath: stale])
    {
      return nil;
    }

  /* Downloaded whole, it needs the site no longer: keep it as it is. */
  if (old != nil && [files fileExistsAtPath: sizeFile])
    {
      NSData *map = [NSData dataWithContentsOfFile:
        [cache stringByAppendingString: @".map"]];
      NSUInteger pieces = [[old componentsSeparatedByString: @"\n"] count];

      if ([map length] == pieces && memchr([map bytes], 0, pieces) == NULL)
        {
          return nil;
        }
    }

  NSString *base = nil;
  NSString *script = MainScript(&base);
  NSString *module = script
    ? Match(script, [infiniteHD stringByAppendingString:
        @"\\.dsk-[A-Za-z0-9_-]+\\.js"]) : nil;
  NSString *text = module
    ? FetchText([NSString stringWithFormat: @"%@/%@", base,
        [module stringByReplacingOccurrencesOfString: @" " withString: @"%20"]])
    : nil;
  NSString *list = text ? Match(text, @"`([0-9a-f.]{1000,})`") : nil;
  NSString *size = text ? Match(text, @"=([0-9]+(?:e[0-9]+)?),[A-Za-z_]+=`")
                        : nil;

  if (list != nil && size != nil)
    {
      NSMutableArray *lines = [NSMutableArray array];

      for (NSString *hash in [list componentsSeparatedByString: @"."])
        {
          [lines addObject: [hash length] ? hash : @"-"];
        }
      NSString *now = [lines componentsJoinedByString: @"\n"];

      if (![now isEqualToString: old])
        {
          NSDateFormatter *date = [[NSDateFormatter alloc] init];

          [date setDateFormat: @"yyyyMMdd HHmmss"];
          NSString *aside = [cache stringByAppendingFormat: @" old %@",
            [date stringFromDate: [NSDate date]]];

          for (NSString *suffix in @[ @"data", @"map", @"disk" ])
            {
              [files moveItemAtPath:
                       [cache stringByAppendingPathExtension: suffix]
                             toPath:
                       [aside stringByAppendingPathExtension: suffix]
                              error: NULL];
            }
          [now writeToFile: manifest atomically: YES
                  encoding: NSUTF8StringEncoding error: NULL];
        }
      [files removeItemAtPath: stale error: NULL];
      [[NSString stringWithFormat: @"%lld", (long long)[size doubleValue]]
        writeToFile: sizeFile atomically: YES
           encoding: NSUTF8StringEncoding error: NULL];
    }
  size = [NSString stringWithContentsOfFile: sizeFile
    encoding: NSUTF8StringEncoding error: NULL];
  if (size == nil || ![files fileExistsAtPath: manifest])
    {
      return [NSString stringWithFormat:
        @"%@ could not be fetched from Infinite Mac.", infiniteHD];
    }
  return nil;
}

- (NSString *) fillInfiniteHD: (NSString *)error
{
  if (error != nil)
    {
      return error;
    }
  if ([self driveHolding: nil] != nil)
    {
      return nil;
    }
  return [self fill: @{
    @"kind": @"chunks", @"url": [Site stringByAppendingString: @"/Disk"],
    @"size": [NSString stringWithContentsOfFile:
               [self path: [[self libraryName]
                            stringByAppendingPathExtension: @"size"]]
               encoding: NSUTF8StringEncoding error: NULL],
    @"chunksize": @"262144", @"writable": @"1",
    @"manifest": [self path: [[self libraryName]
                   stringByAppendingPathExtension: @"chunks"]],
    @"cache": [self path: [@"cache" stringByAppendingPathComponent:
                                      [self libraryName]]] }];
}

- (NSString *) insertInfiniteHDNow
{
  return [self fillInfiniteHD: [self readInfiniteHD]];
}

- (void) reloadCatalog
{
  refresh = YES;
}

- (void) catalogThread: (void (^)(NSArray *, NSString *))done
{
  @autoreleasepool
    {
      NSDictionary *result = [self readCatalog];

      refresh = NO;

      [self performSelectorOnMainThread: @selector(catalogRead:)
        withObject: @[ [done copy], result ] waitUntilDone: NO];
    }
}

- (void) catalogRead: (NSArray *)pair
{
  void (^done)(NSArray *, NSString *) = [pair objectAtIndex: 0];
  NSDictionary *result = [pair objectAtIndex: 1];

  NSMutableArray *items = [NSMutableArray array];

  for (NSDictionary *item in [result objectForKey: @"items"])
    {
      NSString *size = [item objectForKey: @"size"];

      /* 400K floppies have the first file system, which later systems
         dropped. */
      if (mfs || (![size isEqualToString: @"409600"]
                  && ![size isEqualToString: @"419284"]))
        {
          [items addObject: item];
        }
    }
  done([result objectForKey: @"items"] ? items : nil,
       [result objectForKey: @"error"]);
}

- (void) catalog: (void (^)(NSArray *, NSString *))done
{
  [NSThread detachNewThreadSelector: @selector(catalogThread:) toTarget: self
                         withObject: [done copy]];
}

- (void) hdThread: (void (^)(NSString *))done
{
  @autoreleasepool
    {
      NSString *error = [self readInfiniteHD];

      [self performSelectorOnMainThread: @selector(hdRead:)
        withObject: @[ [done copy], error ?: @"" ] waitUntilDone: NO];
    }
}

- (void) hdRead: (NSArray *)pair
{
  void (^done)(NSString *) = [pair objectAtIndex: 0];
  NSString *error = [pair objectAtIndex: 1];

  done([self fillInfiniteHD: [error length] ? error : nil]);
}

- (void) insertInfiniteHD: (void (^)(NSString *))done
{
  /* Its cache must not be renewed under the guest's feet. */
  if ([self driveHolding: nil] != nil)
    {
      done(nil);
      return;
    }
  [NSThread detachNewThreadSelector: @selector(hdThread:) toTarget: self
                         withObject: [done copy]];
}
@end
