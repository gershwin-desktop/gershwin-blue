/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The guest reads files as they are, so host text would show its umlauts as
 * two characters each and its lines run together.  Such a file is opened as
 * a copy in the guest's form, and what the guest saves is converted back.
 * The copy is never deleted while it holds something the original does not,
 * and a change on both sides is kept as two files.
 *
 * Each copy has a folder of its own, so that the window has the file's name.
 * What the guest saves beside it, as with "Save As", is put beside the
 * original, where the user can find it.  The list of copies is kept on disk:
 * after a crash the next start writes back what was saved.
 */

#import <AppKit/AppKit.h>
#import "BlueText.h"
#import "BlueFiles.h"
#import "BlueTextCodec.h"

#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

enum { TextMax = 4 << 20 };

/* The keys of an entry: the original, the copy, the bytes of each when they
   last agreed, and whether the original starts with a byte order mark.
   "Beside" lists files saved next to the copy, by name, with where each went
   and what was put there. */
static NSString * const Original = @"original";
static NSString * const Copy = @"copy";
static NSString * const HostData = @"host";
static NSString * const GuestData = @"guest";
static NSString * const Mark = @"mark";
static NSString * const Beside = @"beside";

static NSMutableArray *entries;
static NSTimer *timer;
/* What was seen changed at the last look, to wait until it is at rest. */
static NSMutableDictionary *pending;
static NSMutableSet *complained;

static NSString *Support(void)
{
  return [NSHomeDirectory() stringByAppendingPathComponent:
                              @"Library/ApplicationSupport/Blue"];
}

static NSString *ListFile(void)
{
  return [Support() stringByAppendingPathComponent: @"TextCopies.plist"];
}

/* Copies must be where the guest can reach them. */
static NSString *CopyFolder(void)
{
  if ([BlueFilesSharedFolder() isEqualToString: @"/"])
    {
      return [Support() stringByAppendingPathComponent: @"Text"];
    }
  return [BlueFilesImportFolder()
           stringByAppendingPathComponent: @"Opened Text"];
}

static void Save(void)
{
  [[NSFileManager defaultManager] createDirectoryAtPath: Support()
    withIntermediateDirectories: YES attributes: nil error: NULL];
  if (![entries writeToFile: ListFile() atomically: YES])
    {
      NSLog(@"Blue: could not write %@", ListFile());
    }
}

/* Writes "data" over "path" in one step, keeping its mode and its extended
   attributes, so that neither a crash nor a full disk leaves half a file. */
static BOOL Replace(NSString *path, NSData *data)
{
  const char *file = [path fileSystemRepresentation];
  char temporary[PATH_MAX];
  struct stat st;
  int there = stat(file, &st) == 0;

  if (there && access(file, W_OK) != 0)
    {
      return NO;
    }
  snprintf(temporary, sizeof(temporary), "%s.XXXXXX", file);
  int fd = mkstemp(temporary);
  if (fd < 0)
    {
      return NO;
    }
  const char *bytes = [data bytes];
  size_t length = [data length], done = 0;
  while (done < length)
    {
      ssize_t n = write(fd, bytes + done, length - done);

      if (n < 0 && errno != EINTR)
        break;
      if (n > 0)
        done += n;
    }
  if (there)
    {
      char names[4096], value[4096];
      ssize_t size = listxattr(file, names, sizeof(names));

      for (char *name = names; name < names + size; name += strlen(name) + 1)
        {
          ssize_t got = getxattr(file, name, value, sizeof(value));

          if (got >= 0)
            fsetxattr(fd, name, value, got, 0);
        }
      fchmod(fd, st.st_mode & 07777);
    }
  else
    {
      mode_t mask = umask(022);

      umask(mask);
      fchmod(fd, 0666 & ~mask);
    }
  BOOL written = done == length && fsync(fd) == 0;
  if (close(fd) != 0)
    written = NO;
  if (!written || rename(temporary, file) != 0)
    {
      unlink(temporary);
      return NO;
    }
  return YES;
}

/* A name not yet taken, with "what" before the extension. */
static NSString *Free(NSString *path, NSString *what)
{
  NSString *extension = [path pathExtension];
  NSString *stem = [extension length] > 0
    ? [path stringByDeletingPathExtension] : path;
  NSString *tried = path;

  for (int n = 1; [[NSFileManager defaultManager] fileExistsAtPath: tried]; n++)
    {
      NSString *number = n > 1 ? [NSString stringWithFormat: @" %d", n] : @"";

      tried = [NSString stringWithFormat: @"%@%@%@", stem, what, number];
      if ([extension length] > 0)
        tried = [tried stringByAppendingPathExtension: extension];
    }
  return tried;
}

static void Complain(NSString *key, NSString *title, NSString *message)
{
  if ([complained containsObject: key])
    {
      return;
    }
  [complained addObject: key];
  NSLog(@"Blue: %@ %@", title, message);
  if ([NSApp isRunning])
    {
      [NSApp activateIgnoringOtherApps: YES];
      NSRunAlertPanel(title, @"%@", @"OK", nil, nil, message);
    }
}

/* Whether "data", changed from what it was, has stayed as it is for a look;
   the guest writes a file in pieces. */
static BOOL AtRest(NSString *path, NSData *data, BOOL now)
{
  if (now || [data isEqual: [pending objectForKey: path]])
    {
      [pending removeObjectForKey: path];
      return YES;
    }
  [pending setObject: data forKey: path];
  return NO;
}

/* Writes back what the guest saved.  NO when some of it is still only in the
   copy. */
static BOOL SyncText(NSMutableDictionary *entry, BOOL now)
{
  NSString *copy = [entry objectForKey: Copy];
  NSData *guest = [NSData dataWithContentsOfFile: copy];

  /* Gone when the guest threw it away: its choice. */
  if (guest == nil || [guest isEqual: [entry objectForKey: GuestData]])
    {
      [pending removeObjectForKey: copy];
      return YES;
    }
  if (!AtRest(copy, guest, now))
    {
      return NO;
    }
  NSMutableData *host = [NSMutableData dataWithLength: 3 * [guest length] + 3];
  [host setLength: BlueTextFromGuest([guest bytes], [guest length],
                      [[entry objectForKey: Mark] boolValue],
                      [host mutableBytes])];

  NSString *original = [entry objectForKey: Original];
  NSData *current = [NSData dataWithContentsOfFile: original];
  NSString *target = original;

  if (current != nil && ![current isEqual: [entry objectForKey: HostData]]
      && ![current isEqual: host])
    {
      target = Free(original, @" (from Blue)");
    }
  if (![current isEqual: host] && !Replace(target, host))
    {
      Complain(copy,
        [NSString stringWithFormat: @"\"%@\" could not be saved.",
                                    [original lastPathComponent]],
        [NSString stringWithFormat:
          @"What was saved in the Blue Environment is kept in \"%@\".", copy]);
      return NO;
    }
  [complained removeObject: copy];
  [entry setObject: guest forKey: GuestData];
  [entry setObject: host forKey: HostData];
  if (![target isEqualToString: original])
    {
      [entry setObject: target forKey: Original];
      Save();
      Complain(target,
        [NSString stringWithFormat: @"\"%@\" was changed here too.",
                                    [original lastPathComponent]],
        [NSString stringWithFormat:
          @"What was saved in the Blue Environment is in \"%@\".",
          [target lastPathComponent]]);
    }
  Save();
  return YES;
}

/* Other files the guest saved in the copy's folder, copied as they are: they
   are the guest's own, with its Finder information and resource fork. */
static BOOL SyncBeside(NSMutableDictionary *entry, BOOL now)
{
  NSString *folder = [[entry objectForKey: Copy]
                       stringByDeletingLastPathComponent];
  NSString *home = [[entry objectForKey: Original]
                     stringByDeletingLastPathComponent];
  NSMutableDictionary *beside = [entry objectForKey: Beside];
  NSFileManager *files = [NSFileManager defaultManager];
  BOOL all = YES;

  for (NSString *name in [files contentsOfDirectoryAtPath: folder error: NULL])
    {
      NSString *path = [folder stringByAppendingPathComponent: name];

      if ([name hasPrefix: @"."]
          || [path isEqualToString: [entry objectForKey: Copy]])
        continue;
      NSData *data = [NSData dataWithContentsOfFile: path];
      NSDictionary *was = [beside objectForKey: name];

      if (data == nil || [data isEqual: [was objectForKey: GuestData]])
        continue;
      if (!AtRest(path, data, now))
        {
          all = NO;
          continue;
        }
      NSString *target = [was objectForKey: Original];
      if (target == nil
          || ![[NSData dataWithContentsOfFile: target]
                isEqual: [was objectForKey: HostData]])
        {
          target = Free([home stringByAppendingPathComponent: name], @"");
        }
      if (!Replace(target, data))
        {
          Complain(path,
            [NSString stringWithFormat: @"\"%@\" could not be saved.", name],
            [NSString stringWithFormat: @"It is kept in \"%@\".", path]);
          all = NO;
          continue;
        }
      char info[32];
      ssize_t size = getxattr([path fileSystemRepresentation],
                       "user.com.apple.FinderInfo", info, sizeof(info));
      if (size > 0)
        setxattr([target fileSystemRepresentation],
                 "user.com.apple.FinderInfo", info, size, 0);
      NSData *fork = [NSData dataWithContentsOfFile:
        [[folder stringByAppendingPathComponent: @".rsrc"]
          stringByAppendingPathComponent: name]];
      if (fork != nil)
        {
          NSString *forks = [[target stringByDeletingLastPathComponent]
                              stringByAppendingPathComponent: @".rsrc"];

          [files createDirectoryAtPath: forks withIntermediateDirectories: YES
                            attributes: nil error: NULL];
          [fork writeToFile: [forks stringByAppendingPathComponent:
                                      [target lastPathComponent]]
                 atomically: YES];
        }
      [beside setObject: [NSDictionary dictionaryWithObjectsAndKeys:
                           data, GuestData, data, HostData, target, Original,
                           nil]
                 forKey: name];
      Save();
    }
  return all;
}

static BOOL Sync(NSMutableDictionary *entry, BOOL now)
{
  BOOL text = SyncText(entry, now);

  return SyncBeside(entry, now) && text;
}

static void Load(void);

@interface BlueTextSync : NSObject
@end

@implementation BlueTextSync

+ (void) tick: (NSTimer *)tick
{
  for (NSMutableDictionary *entry in [NSArray arrayWithArray: entries])
    {
      Sync(entry, NO);
    }
}

/* The guest is shut down by now, or goes with Blue: what it wrote is all
   there is to get. */
+ (void) willTerminate: (NSNotification *)note
{
  for (NSMutableDictionary *entry in [NSArray arrayWithArray: entries])
    {
      Sync(entry, YES);
    }
}

/* At start the guest holds no file open: everything is written back, and
   copies with nothing left in them are removed. */
+ (void) didFinishLaunching: (NSNotification *)note
{
  NSFileManager *files = [NSFileManager defaultManager];

  Load();
  for (NSMutableDictionary *entry in [NSArray arrayWithArray: entries])
    {
      if (Sync(entry, YES))
        {
          [files removeItemAtPath: [[entry objectForKey: Copy]
                                     stringByDeletingLastPathComponent]
                            error: NULL];
          [entries removeObject: entry];
        }
    }
  Save();
  if ([entries count] > 0)
    {
      [BlueTextSync watch];
    }
}

+ (void) watch
{
  if (timer == nil)
    {
      timer = [NSTimer scheduledTimerWithTimeInterval: 1 target: self
                 selector: @selector(tick:) userInfo: nil repeats: YES];
      [[NSRunLoop currentRunLoop] addTimer: timer
                                   forMode: NSModalPanelRunLoopMode];
      [[NSRunLoop currentRunLoop] addTimer: timer
                                   forMode: NSEventTrackingRunLoopMode];
    }
}

+ (void) load
{
  @autoreleasepool
    {
      NSNotificationCenter *center = [NSNotificationCenter defaultCenter];

      pending = [NSMutableDictionary new];
      complained = [NSMutableSet new];
      entries = [NSMutableArray new];
      [center addObserver: self selector: @selector(didFinishLaunching:)
        name: NSApplicationDidFinishLaunchingNotification object: nil];
      [center addObserver: self selector: @selector(willTerminate:)
        name: NSApplicationWillTerminateNotification object: nil];
    }
}

@end

/* The list kept from the last run, read when first needed: NSHomeDirectory()
   is not to be had from +load. */
static void Load(void)
{
  static BOOL loaded;

  if (loaded)
    return;
  loaded = YES;
  NSData *data = [NSData dataWithContentsOfFile: ListFile()];
  if (data != nil)
    {
      id list = [NSPropertyListSerialization propertyListWithData: data
                  options: NSPropertyListMutableContainersAndLeaves
                   format: NULL error: NULL];

      if ([list isKindOfClass: [NSArray class]])
        [entries addObjectsFromArray: list];
    }
}

static BOOL IsTextName(NSString *path)
{
  return [[NSArray arrayWithObjects: @"txt", @"text", @"md", @"markdown",
             @"csv", @"tsv", @"log", nil]
           containsObject: [[path pathExtension] lowercaseString]];
}

/* A file with a resource fork was made by the guest and is its own. */
static BOOL HasFork(NSString *path)
{
  NSString *fork = [[[path stringByDeletingLastPathComponent]
    stringByAppendingPathComponent: @".rsrc"]
    stringByAppendingPathComponent: [path lastPathComponent]];

  return [[NSFileManager defaultManager] fileExistsAtPath: fork];
}

NSString *BlueTextForGuest(NSString *path)
{
  NSFileManager *files = [NSFileManager defaultManager];
  struct stat st;

  Load();
  for (NSMutableDictionary *entry in entries)
    {
      if ([[entry objectForKey: Copy] isEqualToString: path])
        return path;
    }
  if (!IsTextName(path) || HasFork(path)
      || stat([path fileSystemRepresentation], &st) != 0
      || !S_ISREG(st.st_mode) || st.st_size > TextMax
      || access([path fileSystemRepresentation], W_OK) != 0)
    {
      return path;
    }
  NSData *host = [NSData dataWithContentsOfFile: path];
  if (host == nil)
    {
      return path;
    }
  NSMutableData *guest = [NSMutableData dataWithLength: [host length] + 1];
  size_t size = 0;
  int bom = 0;
  BlueTextKind kind = BlueTextToGuest([host bytes], [host length],
                        [guest mutableBytes], &size, &bom);

  if (kind == BlueTextLacking)
    {
      NSInteger answer = NSRunAlertPanel(
        [NSString stringWithFormat:
          @"\"%@\" has characters that programs here cannot show.",
          [path lastPathComponent]],
        @"%@", @"Open in TextEdit", @"Open Here Anyway", @"Cancel",
        @"Opened here it will look garbled, and editing it can damage it.");

      if (answer == NSAlertDefaultReturn)
        [[NSWorkspace sharedWorkspace] openFile: path
                                withApplication: @"TextEdit"];
      return answer == NSAlertAlternateReturn ? path : nil;
    }
  if (kind != BlueTextConverted)
    {
      return path;
    }
  [guest setLength: size];

  NSMutableDictionary *entry = nil;
  for (NSMutableDictionary *each in entries)
    {
      if ([[each objectForKey: Original] isEqualToString: path])
        entry = each;
    }
  if (entry != nil)
    {
      /* Opened again: the guest may still have it, so what it saved goes
         back first, and the copy is renewed only if the file has changed. */
      if (!Sync(entry, YES))
        return [entry objectForKey: Copy];
      if ([[entry objectForKey: Original] isEqualToString: path]
          && [host isEqual: [entry objectForKey: HostData]]
          && [files fileExistsAtPath: [entry objectForKey: Copy]])
        return [entry objectForKey: Copy];
      if (![[entry objectForKey: Original] isEqualToString: path])
        entry = nil;
    }
  NSString *copy = [entry objectForKey: Copy];
  if (copy == nil)
    {
      NSString *folder = nil;

      for (int n = 1; folder == nil || [files fileExistsAtPath: folder]; n++)
        folder = [CopyFolder() stringByAppendingPathComponent:
                                 [NSString stringWithFormat: @"%d", n]];
      if (![files createDirectoryAtPath: folder withIntermediateDirectories: YES
                             attributes: nil error: NULL])
        return path;
      copy = [folder stringByAppendingPathComponent: [path lastPathComponent]];
    }
  if (![guest writeToFile: copy atomically: NO])
    {
      return path;
    }
  /* A plain text document of the guest's editor. */
  static const char info[32] = "TEXTttxt\001";
  setxattr([copy fileSystemRepresentation], "user.com.apple.FinderInfo",
           info, sizeof(info), 0);
  if (entry == nil)
    {
      entry = [NSMutableDictionary dictionary];
      [entries addObject: entry];
    }
  [entry setObject: path forKey: Original];
  [entry setObject: copy forKey: Copy];
  [entry setObject: host forKey: HostData];
  [entry setObject: guest forKey: GuestData];
  [entry setObject: [NSNumber numberWithBool: bom != 0] forKey: Mark];
  if ([entry objectForKey: Beside] == nil)
    [entry setObject: [NSMutableDictionary dictionary] forKey: Beside];
  Save();
  [BlueTextSync watch];
  return copy;
}
