/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The guest sees the shared folder through extfs (Common/BlueExtfs.cpp),
 * where the Finder information of "name" is in its extended attribute or in
 * .finf/name, its resource fork is in .rsrc/name, and it is called what
 * BlueMacName() makes of its name.
 */

#import "BlueFiles.h"
#import "BlueBackends.h"
#import "BlueDiskImages.h"
#import "BlueText.h"
#include "Common/BlueMacName.h"
#include "Common/BlueReach.h"

#include <stdlib.h>
#include <sys/stat.h>
#include <sys/xattr.h>

enum { MacPathMax = 255, ItemMax = 20000 };
static const unsigned long long ByteMax = 2ULL << 30;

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

static BOOL rootAllowed;

void BlueFilesAllowRoot(BOOL allow)
{
  rootAllowed = allow;
}

/* ~/Shared, made if missing. */
static NSString *HomeShared(void)
{
  NSString *folder = [NSHomeDirectory()
                       stringByAppendingPathComponent: @"Shared"];

  [[NSFileManager defaultManager] createDirectoryAtPath: folder
    withIntermediateDirectories: YES attributes: nil error: NULL];
  return folder;
}

NSString *BlueFilesSharedFolder(void)
{
  NSString *folder = [[NSUserDefaults standardUserDefaults]
                       stringForKey: @"BlueSharedFolder"];

  if ([folder length] == 0)
    {
      folder = @"/";
    }
  if ([folder isEqualToString: @"/"])
    {
      return rootAllowed ? folder : HomeShared();
    }
  [[NSFileManager defaultManager] createDirectoryAtPath: folder
    withIntermediateDirectories: YES attributes: nil error: NULL];
  return folder;
}

NSString *BlueFilesVolumeName(void)
{
  NSString *folder = BlueFilesSharedFolder();

  return [folder isEqualToString: @"/"] ? @"Gershwin" : [folder lastPathComponent];
}

NSString *BlueFilesImportFolder(void)
{
  NSString *folder = BlueFilesSharedFolder();

  return [folder isEqualToString: @"/"] ? HomeShared() : folder;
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

      /* In place, extfs reads the attribute itself. */
      if (data[i] == nil || [files fileExistsAtPath: helper]
          || (i == 0 && [from isEqualToString: to]
              && Attribute(from, "user.com.apple.FinderInfo") != nil))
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

/* A name in the shared folder for "name", with "suffix" before its
   extension. */
static NSString *Numbered(NSString *name, NSString *suffix)
{
  NSString *extension = [name pathExtension];

  if ([suffix length] == 0 || [extension length] == 0)
    {
      return [name stringByAppendingString: suffix];
    }
  return [NSString stringWithFormat: @"%@%@.%@",
    [name stringByDeletingPathExtension], suffix, extension];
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
                [to stringByAppendingPathComponent: name]))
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
          NSString *target = [to stringByAppendingPathComponent: name];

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
  NSString *target = [shared stringByAppendingPathComponent: name];
  for (int n = 2; [files fileExistsAtPath: target]; n++)
    {
      if (SameItem(path, target))
        {
          return target;
        }
      target = [shared stringByAppendingPathComponent:
        Numbered(name, [NSString stringWithFormat: @" %d", n])];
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
  NSString *volume = BlueFilesVolumeName();
  NSString *inside = [shared hasSuffix: @"/"]
    ? shared : [shared stringByAppendingString: @"/"];
  NSMutableData *mac = [NSMutableData data];
  char name[BlueMacNameSize];

  BlueMacName([volume fileSystemRepresentation], name);
  [mac appendBytes: name length: MIN(strlen(name), 27)]; /* As extfs does */
  if ([path isEqualToString: shared])
    {
      [mac appendBytes: ":" length: 2];
      return mac;
    }
  if (![path hasPrefix: inside]
      || !BlueReachable([shared fileSystemRepresentation],
                        [path fileSystemRepresentation]))
    {
      return nil;
    }
  for (NSString *part in [[path substringFromIndex: [inside length]]
                           pathComponents])
    {
      if ([part hasPrefix: @"."])
        {
          return nil;                       /* Hidden from the guest */
        }
      BlueMacName([part fileSystemRepresentation], name);
      for (char *c = name; *c != 0; c++)
        {
          if (*c == ':')
            {
              *c = '/';                     /* extfs swaps the two */
            }
        }
      [mac appendBytes: ":" length: 1];
      [mac appendBytes: name length: strlen(name)];
    }
  if ([mac length] > MacPathMax)
    {
      return nil;
    }
  [mac appendBytes: "" length: 1];
  return mac;
}

NSString *BlueFilesMacPath(NSString *hostPath)
{
  NSString *shared = Resolved(BlueFilesSharedFolder());
  NSString *folder = Resolved([hostPath stringByDeletingLastPathComponent]);

  if (shared == nil || folder == nil)
    {
      return nil;
    }
  NSData *mac = MacPath([folder stringByAppendingPathComponent:
                          [hostPath lastPathComponent]], shared);

  return mac ? [NSString stringWithCString: [mac bytes]
                                  encoding: NSMacOSRomanStringEncoding] : nil;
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

/* BlueFilesOpen(), with "open" given the Mac path to hand to the guest. */
static BOOL Open(NSString *hostPath, void (^open)(const char *mac))
{
  NSString *path = Resolved(hostPath);
  NSString *shared = Resolved(BlueFilesSharedFolder());

  if (path == nil || shared == nil)
    {
      return NO;
    }
  NSString *kind = [[path pathExtension] lowercaseString];

  /* A disk image goes into a drive, whether it is one is told from what is
     in it. */
  if (!IsFolder(path)
      && [@[ @"dsk", @"img", @"image", @"iso", @"toast", @"cdr", @"hfv",
             @"dc42", @"diskcopy", @"ima", @"hda", @"cue", @"bin", @"dmg",
             @"gz", @"zip" ] containsObject: kind])
    {
      int disk = BlueDiskImagesOpen(path);

      if (disk != 0)
        {
          return disk > 0;
        }
    }
  if (!IsFolder(path) && [kind isEqualToString: @"bin"] && !IsMacBinary(path))
    {
      NSLog(@"Blue: %@ is not a MacBinary file", path);
      return NO;
    }
  path = BlueTextForGuest(path);
  if (path == nil)
    {
      return YES;                           /* The user decided otherwise */
    }
  NSData *mac = MacPath(path, shared);
  if (mac == nil)
    {
      NSString *folder = Resolved(BlueFilesImportFolder());

      path = folder != nil ? Import(path, folder) : nil;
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
  open([mac bytes]);
  return YES;
}

BOOL BlueFilesOpen(NSString *hostPath)
{
  return Open(hostPath, ^(const char *mac) {
      blueEmu->Open(mac);
    });
}

BOOL BlueFilesOpenWith(NSString *hostPath, uint64_t program)
{
  return Open(hostPath, ^(const char *mac) {
      if (blueEmu->OpenIn != NULL)
        {
          blueEmu->OpenIn(program, mac);
        }
      else
        {
          blueEmu->Open(mac);
        }
    });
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
