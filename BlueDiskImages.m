/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueDiskImages.h"
#import "BlueBackends.h"
#import "BlueLibrary.h"

/* What a disk image's own layout says it is: keys for BlueDisk.h, nil when it
   is nothing the environment can mount.  "mfs" comes out YES for the file
   system of the first floppies. */
static NSDictionary *Describe(NSString *path, BOOL *mfs)
{
  NSFileHandle *file = [NSFileHandle fileHandleForReadingAtPath: path];
  NSData *head = [file readDataOfLength: 0x9400];
  unsigned long long size = [file seekToEndOfFile];
  const uint8_t *p = [head bytes];
  NSUInteger n = [head length];
  NSMutableDictionary *keys = [NSMutableDictionary dictionaryWithDictionary:
    @{ @"kind": @"file", @"url": path }];

  [file closeFile];
  *mfs = NO;
  if (n < 2048)
    {
      return nil;
    }

  /* A raw CD: 2352 bytes a sector, each starting with a sync mark. */
  static const uint8_t sync[12] = { 0, 255, 255, 255, 255, 255,
                                    255, 255, 255, 255, 255, 0 };
  if (memcmp(p, sync, sizeof(sync)) == 0 && size % 2352 == 0)
    {
      [keys setObject: @"2352" forKey: @"sector"];
      return keys;
    }

  /* A DiskCopy 4.2 image: an 84 byte header, the disk, then its tags. */
  if (p[0] < 64 && p[82] == 1 && p[83] == 0)
    {
      unsigned long long data = ((unsigned)p[64] << 24) | (p[65] << 16)
        | (p[66] << 8) | p[67];
      unsigned long long tags = ((unsigned)p[68] << 24) | (p[69] << 16)
        | (p[70] << 8) | p[71];

      if (data > 0 && 84 + data + tags == size)
        {
          [keys setObject: @"84" forKey: @"offset"];
          [keys setObject: [NSString stringWithFormat: @"%llu", data]
                   forKey: @"length"];
          *mfs = n > 84 + 1026 && p[84 + 1024] == 0xd2 && p[84 + 1025] == 0xd7;
          return keys;
        }
    }

  if (p[1024] == 0xd2 && p[1025] == 0xd7)
    {
      *mfs = YES;
      return keys;
    }
  /* A partition map, an HFS or HFS Plus volume, an ISO 9660 disc, or a floppy
     from another kind of computer. */
  if ((p[0] == 'E' && p[1] == 'R' && p[512] == 'P' && p[513] == 'M')
      || (p[1024] == 'B' && p[1025] == 'D')
      || (p[1024] == 'H' && (p[1025] == '+' || p[1025] == 'X'))
      || (n > 0x8006 && memcmp(p + 0x8001, "CD001", 5) == 0)
      || ((p[0] == 0xeb || p[0] == 0xe9) && p[510] == 0x55 && p[511] == 0xaa
          && p[11] == 0 && p[12] == 2 && size <= 2880 * 1024))
    {
      return keys;
    }
  return nil;
}

@interface BlueDiskImages : NSObject
{
  BlueMedia *media;
  /* Images waiting for their volume, and the volume of each that has one. */
  NSMutableArray *waiting;
  NSMutableDictionary *volumes;
  NSArray *before;
  NSTimer *arrival;
  int waited;
  /* The volume being put away, and how far that has come. */
  NSString *leaving;
  NSTimer *departure;
  int step;
}
- (void) setMedia: (BlueMedia *)drives;
- (int) open: (NSString *)path;
- (void) menu: (NSMenu *)menu;
@end

static BlueDiskImages *images;

@implementation BlueDiskImages

- (instancetype) init
{
  if ((self = [super init]))
    {
      waiting = [NSMutableArray array];
      volumes = [NSMutableDictionary dictionary];
    }
  return self;
}

- (void) setMedia: (BlueMedia *)drives
{
  media = drives;
}

static void Cannot(NSString *path, NSString *why)
{
  NSRunAlertPanel(@"The disk image could not be opened", @"%@", @"OK", nil,
    nil, [NSString stringWithFormat: @"“%@”: %@",
                    [path lastPathComponent], why]);
}

- (int) open: (NSString *)path
{
  BOOL mfs;
  NSDictionary *keys;

  if (media == nil)
    {
      return 0;
    }
  keys = Describe(path, &mfs);
  if (keys == nil)
    {
      /* A compressed image, say: the guest's own tools may know it. */
      return 0;
    }
  if (mfs && ![media readsMFS])
    {
      Cannot(path, @"It is a floppy of the first kind (400K), which this "
                   @"system can no longer read.");
      return 1;
    }
  if ([media driveHoldingImage: path] != nil)
    {
      NSString *name = [volumes objectForKey: path];

      if (name != nil)
        {
          BlueLibraryOpenVolume(name);
        }
      return 1;
    }

  blueEmu->SetPaused(0);

  NSArray *names = BlueLibraryVolumeNames();
  NSString *error = [media insertImage: keys];

  if (error != nil)
    {
      Cannot(path, error);
      return 1;
    }
  if ([waiting count] == 0)
    {
      before = names;
      waited = 0;
      arrival = [NSTimer scheduledTimerWithTimeInterval: 0.5 target: self
        selector: @selector(arrived:) userInfo: nil repeats: YES];
    }
  [waiting addObject: path];
  return 1;
}

/* The guest's desktop, where the disk's icon appears, is not on screen: open
   the disk's window once it has been mounted. */
- (void) arrived: (NSTimer *)timer
{
  NSArray *now = BlueLibraryVolumeNames();

  /* It reads a disk only while it runs. */
  blueEmu->SetPaused(0);
  for (NSString *name in now)
    {
      if (![before containsObject: name] && [waiting count] > 0)
        {
          [volumes setObject: name forKey: [waiting objectAtIndex: 0]];
          [waiting removeObjectAtIndex: 0];
          BlueLibraryOpenVolume(name);
          waited = 0;
        }
    }
  before = now;
  if ([waiting count] > 0 && ++waited > 40)
    {
      NSString *path = [waiting objectAtIndex: 0];
      NSString *drive = [media driveHoldingImage: path];

      [waiting removeObjectAtIndex: 0];
      waited = 0;
      if (drive != nil)
        {
          [[NSFileManager defaultManager] removeItemAtPath: drive error: NULL];
        }
      Cannot(path, @"The environment could not read it.");
    }
  if ([waiting count] == 0)
    {
      [arrival invalidate];
      arrival = nil;
    }
}

- (void) menu: (NSMenu *)menu
{
  NSMenu *eject = [[NSMenu alloc] initWithTitle: @"Eject"];

  for (NSString *path in [volumes keysSortedByValueUsingSelector:
                           @selector(caseInsensitiveCompare:)])
    {
      if ([media driveHoldingImage: path] != nil)
        {
          NSMenuItem *item = (NSMenuItem *)[eject
            addItemWithTitle: [volumes objectForKey: path]
                      action: @selector(eject:) keyEquivalent: @""];

          [item setTarget: self];
          [item setRepresentedObject: path];
        }
    }
  if ([eject numberOfItems] > 0)
    {
      [menu setSubmenu: eject
               forItem: [menu addItemWithTitle: @"Eject" action: NULL
                                 keyEquivalent: @""]];
    }
}

static void CommandKey(int code)
{
  blueEmu->Key(0x37, 1);
  blueEmu->Key(code, 1);
  blueEmu->Key(code, 0);
  blueEmu->Key(0x37, 0);
}

/* Whether the front window, palettes aside, is "name"'s. */
static BOOL InFront(NSString *name)
{
  BlueEmuWindow list[64];
  int n = blueEmu->Windows(list, 64);
  NSData *title = [name dataUsingEncoding: NSMacOSRomanStringEncoding];

  for (int i = 0; i < n; i++)
    {
      if (!list[i].floating)
        {
          return list[i].hilited && strlen(list[i].title) == [title length]
            && memcmp(list[i].title, [title bytes], [title length]) == 0;
        }
    }
  return NO;
}

/* Has the Finder put the disk away, as its own eject does: its icon is on the
   desktop, which is not on screen, so open its window, go up from it, which
   selects the icon, and Put Away.  No key is sent until that window is the
   front one. */
- (void) eject: (NSMenuItem *)item
{
  NSString *path = [item representedObject];

  leaving = [volumes objectForKey: path];
  if (leaving == nil || ![BlueLibraryVolumeNames() containsObject: leaving])
    {
      NSString *drive = [media driveHoldingImage: path];

      if (drive != nil)
        {
          [[NSFileManager defaultManager] removeItemAtPath: drive error: NULL];
        }
      return;
    }
  blueEmu->SetPaused(0);
  BlueLibraryOpenVolume(leaving);
  step = 0;
  [departure invalidate];
  departure = [NSTimer scheduledTimerWithTimeInterval: 0.5 target: self
    selector: @selector(leave:) userInfo: nil repeats: YES];
}

- (void) leave: (NSTimer *)timer
{
  if (step == 0 && InFront(leaving))
    {
      CommandKey(0x3e);              /* Up arrow */
      step = 1;
    }
  else if (step == 1)
    {
      CommandKey(0x10);              /* Y */
      step = 2;
    }
  else if (step >= 2 && ![BlueLibraryVolumeNames() containsObject: leaving])
    {
      [timer invalidate];
      return;
    }
  else if (step >= 1)
    {
      step++;
    }
  if (step > 20 || (step == 0 && ++waited > 20))
    {
      [timer invalidate];
      NSRunAlertPanel(@"The disk could not be ejected", @"%@", @"OK", nil,
        nil, [NSString stringWithFormat:
          @"Something on “%@” may still be open.", leaving]);
    }
}
@end

static BlueDiskImages *Images(void)
{
  if (images == nil)
    {
      images = [[BlueDiskImages alloc] init];
    }
  return images;
}

void BlueDiskImagesUse(BlueMedia *media)
{
  [Images() setMedia: media];
}

int BlueDiskImagesOpen(NSString *path)
{
  return [Images() open: path];
}

void BlueDiskImagesMenu(NSMenu *menu)
{
  [Images() menu: menu];
}
