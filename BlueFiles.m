/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * The guest sees the shared folder through SheepRazor's extfs, where the
 * Finder information of "name" is in .finf/name and its resource fork in
 * .rsrc/name, names are cut to 31 bytes and are passed on byte for byte.
 */

#import "BlueFiles.h"
#import "Emulator/BlueEmu.h"

#include <stdlib.h>
#include <sys/stat.h>
#include <sys/xattr.h>

enum { MacNameMax = 31, MacPathMax = 255, ItemMax = 20000 };
static const unsigned long long ByteMax = 2ULL << 30;

NSString *BlueFilesSharedFolder(void)
{
  NSString *folder = [[NSUserDefaults standardUserDefaults]
                       stringForKey: @"BlueSharedFolder"];

  if ([folder length] == 0)
    {
      folder = [NSHomeDirectory()
                 stringByAppendingPathComponent: @"Blue Environment Shared"];
    }
  [[NSFileManager defaultManager] createDirectoryAtPath: folder
    withIntermediateDirectories: YES attributes: nil error: NULL];
  return folder;
}

/* The path with no symbolic links in it, nil when there is nothing there. */
static NSString *Resolved(NSString *path)
{
  char *real = realpath([path fileSystemRepresentation], NULL);
  NSString *result = nil;

  if (real != NULL)
    {
      result = [[NSFileManager defaultManager]
                 stringWithFileSystemRepresentation: real length: strlen(real)];
      free(real);
    }
  return result;
}

static BOOL IsFolder(NSString *path)
{
  BOOL folder = NO;

  return [[NSFileManager defaultManager] fileExistsAtPath: path
                                              isDirectory: &folder] && folder;
}

static NSString *Helper(NSString *path, NSString *kind)
{
  return [[[path stringByDeletingLastPathComponent]
            stringByAppendingPathComponent: kind]
           stringByAppendingPathComponent: [path lastPathComponent]];
}

static NSData *Attribute(NSString *path, const char *name)
{
  const char *file = [path fileSystemRepresentation];
  ssize_t size = getxattr(file, name, NULL, 0);

  if (size <= 0)
    {
      return nil;
    }
  NSMutableData *data = [NSMutableData dataWithLength: size];
  size = getxattr(file, name, [data mutableBytes], size);
  if (size <= 0)
    {
      return nil;
    }
  [data setLength: size];
  return data;
}

static uint32_t Big32(const uint8_t *p)
{
  return ((uint32_t)p[0] << 24) | (p[1] << 16) | (p[2] << 8) | p[3];
}

/* An entry of the AppleDouble file "._name": 2 is the resource fork, 9 the
   Finder information. */
static NSData *Sidecar(NSString *path, uint32_t wanted)
{
  NSString *sidecar = [[path stringByDeletingLastPathComponent]
    stringByAppendingPathComponent:
      [@"._" stringByAppendingString: [path lastPathComponent]]];
  NSData *data = [NSData dataWithContentsOfFile: sidecar];
  const uint8_t *p = [data bytes];
  NSUInteger length = [data length];

  if (length < 26 || Big32(p) != 0x00051607)
    {
      return nil;
    }
  unsigned count = (p[24] << 8) | p[25];
  for (unsigned i = 0; i < count && 26 + 12 * (i + 1) <= length; i++)
    {
      const uint8_t *entry = p + 26 + 12 * i;
      uint32_t offset = Big32(entry + 4), size = Big32(entry + 8);

      if (Big32(entry) == wanted && size > 0 && offset <= length
          && size <= length - offset)
        {
          return [data subdataWithRange: NSMakeRange(offset, size)];
        }
    }
  return nil;
}

/* The 32 bytes of Finder information and the resource fork of a file,
   wherever this system keeps them: extfs's own helper files, the extended
   attributes of Gershwin's file manager, or an AppleDouble file. */
static NSData *FinderInfo(NSString *path)
{
  NSData *info = [NSData dataWithContentsOfFile: Helper(path, @".finf")];

  if (info == nil)
    {
      info = Attribute(path, "user.com.apple.FinderInfo");
    }
  if (info == nil)
    {
      info = Sidecar(path, 9);
    }
  if ([info length] < 16)
    {
      /* Compact Pro archives are the one kind extfs does not know. */
      if ([[[path pathExtension] lowercaseString] isEqualToString: @"cpt"])
        {
          static const char compact[32] = "PACTSITx\001\000";

          return [NSData dataWithBytes: compact length: 32];
        }
      return nil;
    }
  return [info length] > 32 ? [info subdataWithRange: NSMakeRange(0, 32)] : info;
}

static NSData *ResourceFork(NSString *path)
{
  NSData *fork = [NSData dataWithContentsOfFile: Helper(path, @".rsrc")];

  if (fork == nil)
    {
      fork = Attribute(path, "user.com.apple.ResourceFork");
    }
  if (fork == nil)
    {
      fork = Sidecar(path, 2);
    }
  return [fork length] > 0 ? fork : nil;
}

/* Writes the helper files extfs reads, those that are not there yet. */
static BOOL GiveMetadata(NSString *from, NSString *to)
{
  NSFileManager *files = [NSFileManager defaultManager];
  NSString *kinds[2] = { @".finf", @".rsrc" };
  NSData *data[2] = { FinderInfo(from), ResourceFork(from) };

  for (int i = 0; i < 2; i++)
    {
      NSString *helper = Helper(to, kinds[i]);

      if (data[i] == nil || [files fileExistsAtPath: helper])
        {
          continue;
        }
      [files createDirectoryAtPath: [helper stringByDeletingLastPathComponent]
        withIntermediateDirectories: YES attributes: nil error: NULL];
      if (![data[i] writeToFile: helper atomically: NO])
        {
          return NO;
        }
    }
  return YES;
}

/* The names in a folder that are items, not metadata. */
static NSArray *Items(NSString *folder)
{
  NSMutableArray *items = [NSMutableArray array];

  for (NSString *name in [[NSFileManager defaultManager]
                           contentsOfDirectoryAtPath: folder error: NULL])
    {
      if (![name hasPrefix: @"."])
        {
          [items addObject: name];
        }
    }
  return items;
}

/* What the guest calls a file from elsewhere: ASCII, since it would read
   other UTF-8 as MacRoman, without colons, and short enough. */
static NSString *MacName(NSString *name, NSString *suffix)
{
  NSString *plain = [name decomposedStringWithCanonicalMapping];
  NSMutableString *out = [NSMutableString string];

  for (NSUInteger i = 0; i < [plain length]; i++)
    {
      unichar c = [plain characterAtIndex: i];

      if (c >= 0x300 && c < 0x370)
        {
          continue;                         /* An accent */
        }
      if (c == ':' || c == '/')
        {
          c = '-';
        }
      else if (c < 32 || c > 126)
        {
          c = '_';
        }
      [out appendFormat: @"%C", c];
    }
  if ([out hasPrefix: @"."])
    {
      [out replaceCharactersInRange: NSMakeRange(0, 1) withString: @"_"];
    }
  /* extfs knows file types by lower case extensions.  "Version 4.0 Pack"
     has none. */
  NSString *extension = [out pathExtension];
  BOOL has = [extension length] > 0 && [extension length] < 6
    && [extension rangeOfString: @" "].location == NSNotFound;
  NSString *stem = has ? [out stringByDeletingPathExtension] : out;
  extension = has
    ? [@"." stringByAppendingString: [extension lowercaseString]] : @"";
  NSUInteger room = MacNameMax - [suffix length] - [extension length];
  if ([stem length] > room)
    {
      stem = [stem substringToIndex: room];
    }
  return [NSString stringWithFormat: @"%@%@%@", stem, suffix, extension];
}

/* Whether a copy made earlier still is what it was copied from. */
static BOOL SameItem(NSString *from, NSString *to)
{
  if (IsFolder(from) != IsFolder(to))
    {
      return NO;
    }
  if (IsFolder(from))
    {
      NSArray *items = Items(from);

      if ([items count] != [Items(to) count])
        {
          return NO;
        }
      for (NSString *name in items)
        {
          if (!SameItem([from stringByAppendingPathComponent: name],
                [to stringByAppendingPathComponent: MacName(name, @"")]))
            {
              return NO;
            }
        }
      return YES;
    }
  NSData *fork = ResourceFork(from), *copy = ResourceFork(to);

  return [[NSFileManager defaultManager] contentsEqualAtPath: from andPath: to]
    && (fork == copy || [fork isEqual: copy]);
}

/* Refuses to copy more than anyone would mean to. */
static BOOL Fits(NSString *path, NSUInteger *items, unsigned long long *bytes)
{
  struct stat st;

  if (stat([path fileSystemRepresentation], &st) != 0
      || !(S_ISREG(st.st_mode) || S_ISDIR(st.st_mode)))
    {
      return NO;
    }
  if (++*items > ItemMax)
    {
      return NO;
    }
  if (S_ISREG(st.st_mode))
    {
      *bytes += st.st_size;
      return *bytes <= ByteMax;
    }
  for (NSString *name in Items(path))
    {
      NSString *item = [path stringByAppendingPathComponent: name];
      struct stat link;

      /* A linked folder is left out: it may lead anywhere, or back here. */
      if (lstat([item fileSystemRepresentation], &link) != 0
          || (S_ISLNK(link.st_mode) && IsFolder(item))
          || stat([item fileSystemRepresentation], &link) != 0)
        {
          continue;
        }
      if (!Fits(item, items, bytes))
        {
          return NO;
        }
    }
  return YES;
}

static BOOL CopyItem(NSString *from, NSString *to)
{
  NSFileManager *files = [NSFileManager defaultManager];

  if (IsFolder(from))
    {
      if (![files createDirectoryAtPath: to withIntermediateDirectories: NO
                             attributes: nil error: NULL])
        {
          return NO;
        }
      for (NSString *name in Items(from))
        {
          NSString *item = [from stringByAppendingPathComponent: name];
          struct stat link;

          if (lstat([item fileSystemRepresentation], &link) != 0
              || (S_ISLNK(link.st_mode)
                  && (IsFolder(item) || Resolved(item) == nil))
              || !(S_ISREG(link.st_mode) || S_ISDIR(link.st_mode)
                   || S_ISLNK(link.st_mode)))
            {
              continue;
            }
          NSString *target = [to stringByAppendingPathComponent:
                                   MacName(name, @"")];
          for (int n = 2; [files fileExistsAtPath: target]; n++)
            {
              target = [to stringByAppendingPathComponent:
                MacName(name, [NSString stringWithFormat: @" %d", n])];
            }
          if (!CopyItem(Resolved(item), target))
            {
              return NO;
            }
        }
      return GiveMetadata(from, to);
    }
  NSData *data = [NSData dataWithContentsOfFile: from
                   options: NSDataReadingMappedIfSafe error: NULL];

  return data != nil && [data writeToFile: to atomically: NO]
    && GiveMetadata(from, to);
}

/* Where in the shared folder this now is, copied there if need be. */
static NSString *Import(NSString *path, NSString *shared)
{
  NSFileManager *files = [NSFileManager defaultManager];
  NSString *name = [path lastPathComponent];
  NSUInteger items = 0;
  unsigned long long bytes = 0;

  if ([shared hasPrefix: [path stringByAppendingString: @"/"]]
      || [path isEqualToString: @"/"] || !Fits(path, &items, &bytes))
    {
      NSLog(@"Blue: %@ is too large or cannot be copied", path);
      return nil;
    }
  NSString *target = [shared stringByAppendingPathComponent:
                               MacName(name, @"")];
  for (int n = 2; [files fileExistsAtPath: target]; n++)
    {
      if (SameItem(path, target))
        {
          return target;
        }
      target = [shared stringByAppendingPathComponent:
        MacName(name, [NSString stringWithFormat: @" %d", n])];
    }
  if (!CopyItem(path, target))
    {
      NSLog(@"Blue: could not copy %@ to %@", path, target);
      [files removeItemAtPath: target error: NULL];
      return nil;
    }
  return target;
}

/* The Mac path, as bytes, of something inside the shared folder; nil when
   the guest cannot name it there. */
static NSData *MacPath(NSString *path, NSString *shared)
{
  NSString *volume = [shared lastPathComponent];
  NSMutableData *mac = [NSMutableData data];
  NSString *folder = shared;

  [mac appendData: [volume dataUsingEncoding: NSUTF8StringEncoding]];
  if ([mac length] > 27)
    {
      [mac setLength: 27];                  /* As extfs names the volume */
    }
  if ([path isEqualToString: shared])
    {
      [mac appendBytes: ":" length: 2];
      return mac;
    }
  if (![path hasPrefix: [shared stringByAppendingString: @"/"]])
    {
      return nil;
    }
  for (NSString *name in [[path substringFromIndex: [shared length] + 1]
                           pathComponents])
    {
      NSMutableData *part = [[name dataUsingEncoding: NSUTF8StringEncoding]
                              mutableCopy];

      if ([name hasPrefix: @"."])
        {
          return nil;                       /* Hidden from the guest */
        }
      if ([part length] > MacNameMax)
        {
          /* Only if no other name is cut to the same. */
          int alike = 0;

          [part setLength: MacNameMax];
          for (NSString *other in Items(folder))
            {
              NSData *bytes = [other dataUsingEncoding: NSUTF8StringEncoding];

              if ([bytes length] >= MacNameMax
                  && memcmp([bytes bytes], [part bytes], MacNameMax) == 0)
                {
                  alike++;
                }
            }
          if (alike > 1)
            {
              return nil;
            }
        }
      uint8_t *p = [part mutableBytes];
      for (NSUInteger i = 0; i < [part length]; i++)
        {
          if (p[i] == ':')
            {
              p[i] = '/';                   /* extfs swaps the two */
            }
        }
      [mac appendBytes: ":" length: 1];
      [mac appendData: part];
      folder = [folder stringByAppendingPathComponent: name];
    }
  if ([mac length] > MacPathMax)
    {
      return nil;
    }
  [mac appendBytes: "" length: 1];
  return mac;
}

/* A MacBinary header, so that other ".bin" files are left alone. */
static BOOL IsMacBinary(NSString *path)
{
  NSFileHandle *file = [NSFileHandle fileHandleForReadingAtPath: path];
  NSData *data = [file readDataOfLength: 128];
  const uint8_t *p = [data bytes];

  [file closeFile];
  return [data length] == 128 && p[0] == 0 && p[74] == 0 && p[82] == 0
    && p[1] >= 1 && p[1] <= 63 && Big32(p + 83) < 0x800000
    && Big32(p + 87) < 0x800000;
}

BOOL BlueFilesOpen(NSString *hostPath)
{
  NSString *path = Resolved(hostPath);
  NSString *shared = Resolved(BlueFilesSharedFolder());

  if (path == nil || shared == nil)
    {
      return NO;
    }
  if (!IsFolder(path)
      && [[[path pathExtension] lowercaseString] isEqualToString: @"bin"]
      && !IsMacBinary(path))
    {
      NSLog(@"Blue: %@ is not a MacBinary file", path);
      return NO;
    }
  NSData *mac = MacPath(path, shared);
  if (mac == nil)
    {
      path = Import(path, shared);
      mac = path != nil ? MacPath(path, shared) : nil;
    }
  else if (![path isEqualToString: shared])
    {
      /* Put there by a program that keeps the metadata its own way. */
      GiveMetadata(path, path);
    }
  if (mac == nil)
    {
      return NO;
    }
  BlueEmuOpen([mac bytes]);
  return YES;
}

NSArray *BlueFilesDragTypes(void)
{
  return @[ NSFilenamesPboardType ];
}

NSDragOperation BlueFilesDragOperation(id<NSDraggingInfo> info)
{
  NSDragOperation mask = [info draggingSourceOperationMask];

  if (![[[info draggingPasteboard] types]
         containsObject: NSFilenamesPboardType])
    {
      return NSDragOperationNone;
    }
  if (mask & NSDragOperationCopy)
    {
      return NSDragOperationCopy;
    }
  return mask & NSDragOperationGeneric;
}

BOOL BlueFilesPerformDrop(id<NSDraggingInfo> info)
{
  id names = [[info draggingPasteboard]
               propertyListForType: NSFilenamesPboardType];
  BOOL any = NO;

  if (![names isKindOfClass: [NSArray class]])
    {
      return NO;
    }
  for (NSString *name in names)
    {
      any |= BlueFilesOpen(name);
    }
  return any;
}
