/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueDiskImages.h"
#import "BlueBackends.h"
#import "BlueLibrary.h"
#import "BluePreferences.h"

#include "BlueDiskFormat.h"
#include "BlueNewDisk.h"

/* The images the person lets the environment change. */
static NSString * const WritableDefault = @"BlueWritableImages";

static BOOL MayWrite(NSString *path)
{
  return [[[NSUserDefaults standardUserDefaults]
            stringArrayForKey: WritableDefault] containsObject: path];
}

static void AllowWrite(NSString *path, BOOL allow)
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSMutableArray *paths = [NSMutableArray arrayWithArray:
    [defaults stringArrayForKey: WritableDefault] ?: @[]];

  [paths removeObject: path];
  if (allow)
    {
      [paths addObject: path];
    }
  [defaults setObject: paths forKey: WritableDefault];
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
  /* The backend's folder, and whether it attaches what is in Disks there. */
  NSString *folder;
  BOOL atStart;
  /* Shown while an image is unpacked; one at a time, the others wait. */
  NSWindow *unpacking;
  NSMutableArray *packed;
  /* The new disk panel's choices. */
  NSSavePanel *panel;
  BluePopUp *kinds, *sizes;
}
- (void) setMedia: (BlueMedia *)drives folder: (NSString *)path
         attaches: (BOOL)attaches;
- (void) choose: (id)sender;
- (void) newDisk: (id)sender;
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
      packed = [NSMutableArray array];
    }
  return self;
}

- (void) setMedia: (BlueMedia *)drives folder: (NSString *)path
         attaches: (BOOL)attaches
{
  media = drives;
  folder = path;
  atStart = attaches;
}

static void Cannot(NSString *path, NSString *why)
{
  NSRunAlertPanel(@"The disk image could not be opened", @"%@", @"OK", nil,
    nil, [NSString stringWithFormat: @"“%@”: %@",
                    [path lastPathComponent], why]);
}

/* Puts the plain image at "file", which is "path" or what was unpacked from
   it, into a drive. */
- (void) insert: (NSString *)file from: (NSString *)path
{
  BlueImageInfo info;

  if (BlueImageProbe([file fileSystemRepresentation], &info) != 1)
    {
      Cannot(path, info.what[0] ? [NSString stringWithUTF8String: info.what]
                                : @"It holds no disk the environment knows.");
      return;
    }
  if (info.mfs && ![media readsMFS])
    {
      Cannot(path, @"It is a floppy of the first kind (400K), which this "
                   @"system can no longer read.");
      return;
    }

  /* An unpacked copy is never written: the changes would not reach the file
     the person knows. */
  BOOL write = info.writable && MayWrite(path) && [file isEqualToString: path]
    && [[NSFileManager defaultManager] isWritableFileAtPath: file];

  if (BlueImageInUse([file fileSystemRepresentation], write))
    {
      if (!write || BlueImageInUse([file fileSystemRepresentation], 0))
        {
          Cannot(path, @"Another environment is using it.");
          return;
        }
      if (NSRunAlertPanel(@"The disk is in use", @"%@", @"Open Locked",
            @"Cancel", nil, [NSString stringWithFormat: @"Another environment "
              @"is reading “%@”, so it cannot be changed here.",
              [path lastPathComponent]]) != NSAlertDefaultReturn)
        {
          return;
        }
      write = NO;
    }

  NSMutableDictionary *keys = [NSMutableDictionary dictionaryWithDictionary:
    @{ @"kind": @"file", @"url": file,
       @"offset": [NSString stringWithFormat: @"%lld", info.offset] }];

  if (info.length > 0)
    {
      [keys setObject: [NSString stringWithFormat: @"%lld", info.length]
               forKey: @"length"];
    }
  if (info.sector > 0)
    {
      [keys setObject: [NSString stringWithFormat: @"%d", info.sector]
               forKey: @"sector"];
    }
  if (write)
    {
      [keys setObject: @"1" forKey: @"writable"];
    }

  blueEmu->SetPaused(0);

  NSArray *names = BlueLibraryVolumeNames();
  NSString *error = [media insertImage: keys];

  if (error != nil)
    {
      Cannot(path, error);
      return;
    }
  /* The environment asks what to do with a blank disk itself. */
  if (strcmp(info.what, "Blank disk") == 0)
    {
      return;
    }
  if ([waiting count] == 0)
    {
      before = names;
      waited = 0;
      arrival = [NSTimer scheduledTimerWithTimeInterval: 0.5 target: self
        selector: @selector(arrived:) userInfo: nil repeats: YES];
    }
  [waiting addObject: file];
}

/* Where the unpacked copy of "path" is kept. */
- (NSString *) copyOf: (NSString *)path
{
  NSDictionary *a = [[NSFileManager defaultManager]
    fileAttributesAtPath: path traverseLink: YES];

  /* A changed file is unpacked afresh. */
  return [[folder stringByAppendingPathComponent: @"media/unpacked"]
    stringByAppendingPathComponent: [NSString stringWithFormat:
      @"%@-%llu-%.0f.img",
      [[path lastPathComponent] stringByDeletingPathExtension],
      [a fileSize], [[a fileModificationDate] timeIntervalSince1970]]];
}

/* Runs on a thread of its own. */
- (void) unpack: (NSArray *)pair
{
  @autoreleasepool
    {
      NSString *path = [pair objectAtIndex: 0];
      NSString *out = [pair objectAtIndex: 1];
      NSString *part = [out stringByAppendingString: @".part"];
      NSFileManager *files = [NSFileManager defaultManager];
      char error[256] = "";
      BlueImageInfo info;
      int ok = BlueImageUnpack([path fileSystemRepresentation],
        [part fileSystemRepresentation], error, sizeof(error));

      /* A packed image may hold another packed one. */
      for (int i = 0; ok && i < 2
             && BlueImageProbe([part fileSystemRepresentation], &info) == 2; i++)
        {
          NSString *next = [part stringByAppendingString: @"2"];

          ok = BlueImageUnpack([part fileSystemRepresentation],
            [next fileSystemRepresentation], error, sizeof(error));
          [files removeItemAtPath: part error: NULL];
          if (ok)
            {
              ok = [files moveItemAtPath: next toPath: part error: NULL];
            }
        }
      if (ok)
        {
          ok = [files moveItemAtPath: part toPath: out error: NULL];
        }
      [files removeItemAtPath: part error: NULL];
      [self performSelectorOnMainThread: @selector(unpacked:)
        withObject: @[ path, out, ok ? @"" : [NSString stringWithUTF8String:
                         error] ?: @"It could not be unpacked." ]
        waitUntilDone: NO];
    }
}

- (void) unpacked: (NSArray *)result
{
  NSString *path = [result objectAtIndex: 0];
  NSString *error = [result objectAtIndex: 2];

  [unpacking close];
  unpacking = nil;
  if ([error length] > 0)
    {
      Cannot(path, error);
    }
  else
    {
      [self insert: [result objectAtIndex: 1] from: path];
    }
  if ([packed count] > 0 && unpacking == nil)
    {
      NSArray *next = [packed objectAtIndex: 0];

      [packed removeObjectAtIndex: 0];
      [self startUnpacking: [next objectAtIndex: 0] to: [next objectAtIndex: 1]];
    }
}

- (void) startUnpacking: (NSString *)path to: (NSString *)out
{
  if (unpacking != nil)
    {
      [packed addObject: @[ path, out ]];
      return;
    }
  [[NSFileManager defaultManager]
    createDirectoryAtPath: [out stringByDeletingLastPathComponent]
    withIntermediateDirectories: YES attributes: nil error: NULL];
  unpacking = [[NSWindow alloc] initWithContentRect: NSMakeRect(0, 0, 380, 60)
    styleMask: NSTitledWindowMask backing: NSBackingStoreBuffered defer: NO];
  [unpacking setTitle: @"Blue"];
  [unpacking setReleasedWhenClosed: NO];

  NSTextField *text = [[NSTextField alloc]
    initWithFrame: NSMakeRect(20, 20, 340, 22)];

  [text setStringValue: [NSString stringWithFormat: @"Unpacking “%@”...",
                          [path lastPathComponent]]];
  [text setBezeled: NO];
  [text setDrawsBackground: NO];
  [text setEditable: NO];
  [[unpacking contentView] addSubview: text];
  [unpacking center];
  [unpacking makeKeyAndOrderFront: nil];
  [NSThread detachNewThreadSelector: @selector(unpack:) toTarget: self
                         withObject: @[ path, out ]];
}

/* For a backend that takes its disks when it starts. */
- (void) keepForStart: (NSString *)path
{
  NSFileManager *files = [NSFileManager defaultManager];
  NSString *disks = [folder stringByAppendingPathComponent: @"Disks"];
  NSString *link = [disks stringByAppendingPathComponent:
                            [path lastPathComponent]];

  if (NSRunAlertPanel(@"Attach at the next start?", @"%@", @"Attach",
        @"Cancel", nil, [NSString stringWithFormat: @"This environment takes "
          @"disks only when it starts. “%@” can be there the next time.",
          [path lastPathComponent]]) != NSAlertDefaultReturn)
    {
      return;
    }
  [files createDirectoryAtPath: disks withIntermediateDirectories: YES
                    attributes: nil error: NULL];
  if (![files fileExistsAtPath: link]
      && ![files createSymbolicLinkAtPath: link pathContent: path])
    {
      Cannot(path, @"It could not be added to the Disks folder.");
    }
}

- (int) open: (NSString *)path
{
  BlueImageInfo info;
  int kind;

  if (media == nil && !atStart)
    {
      return 0;
    }
  kind = BlueImageProbe([path fileSystemRepresentation], &info);
  if (kind == 0)
    {
      if (info.what[0] == 0)
        {
          return 0;                     /* some other file */
        }
      Cannot(path, [NSString stringWithUTF8String: info.what]);
      return 1;
    }
  if (media == nil)
    {
      if (kind != 1)
        {
          return 0;
        }
      [self keepForStart: path];
      return 1;
    }

  NSString *file = kind == 2 ? [self copyOf: path] : path;

  if ([media driveHoldingImage: file] != nil)
    {
      NSString *name = [volumes objectForKey: file];

      if (name != nil)
        {
          BlueLibraryOpenVolume(name);
        }
      return 1;
    }
  if (kind == 2 && ![[NSFileManager defaultManager] fileExistsAtPath: file])
    {
      [self startUnpacking: path to: file];
      return 1;
    }
  [self insert: file from: path];
  return 1;
}

- (void) choose: (id)sender
{
  NSOpenPanel *open = [NSOpenPanel openPanel];
  NSButton *change = [[NSButton alloc]
    initWithFrame: NSMakeRect(0, 0, 320, 24)];

  if (media == nil && !atStart)
    {
      return;
    }
  [change setButtonType: NSSwitchButton];
  [change setTitle: @"Allow changes to the disk"];
  [open setTitle: @"Open Disk Image"];
  [open setAccessoryView: change];
  [open setAllowsMultipleSelection: NO];
  [NSApp activateIgnoringOtherApps: YES];
  if ([open runModalForTypes: nil] != NSOKButton)
    {
      return;
    }
  NSString *path = [[[open filenames] firstObject]
                     stringByResolvingSymlinksInPath];

  /* Unticked leaves what was allowed before, as for a disk Blue made. */
  if ([change state] == NSOnState)
    {
      AllowWrite(path, YES);
    }
  if ([self open: path] == 0)
    {
      Cannot(path, @"It is not a disk image the environment knows.");
    }
}

/* The sizes on offer, in megabytes. */
static const int Sizes[] = { 20, 100, 250, 500, 1000, 2047 };

- (void) kindChosen: (id)sender
{
  BlueNewKind kind = (BlueNewKind)[kinds indexOfSelectedItem];

  [sizes setEnabled: kind == BlueNewVolume || kind == BlueNewSCSI];
  [panel setRequiredFileType: kind == BlueNewSCSI ? @"hda" : @"dsk"];
}

- (void) newDisk: (id)sender
{
  NSView *choices = [[NSView alloc] initWithFrame: NSMakeRect(0, 0, 400, 62)];

  panel = [NSSavePanel savePanel];
  kinds = [[BluePopUp alloc] initWithFrame: NSMakeRect(60, 36, 330, 22)
                                 pullsDown: NO];
  [kinds addItemsWithTitles: @[ @"Floppy, 800K", @"Floppy, 1.4 MB",
    @"Hard disk, for emulators", @"Hard disk, for SCSI card adapters" ]];
  [kinds selectItemAtIndex: BlueNewVolume];
  [kinds setTarget: self];
  [kinds setAction: @selector(kindChosen:)];
  sizes = [[BluePopUp alloc] initWithFrame: NSMakeRect(60, 6, 130, 22)
                                 pullsDown: NO];
  for (int i = 0; i < (int)(sizeof(Sizes) / sizeof(Sizes[0])); i++)
    {
      [sizes addItemWithTitle: Sizes[i] < 1000
        ? [NSString stringWithFormat: @"%d MB", Sizes[i]]
        : [NSString stringWithFormat: @"%d GB", (Sizes[i] + 1) / 1000]];
    }
  [sizes selectItemAtIndex: 1];
  for (NSArray *label in @[ @[ @"Kind:", @36 ], @[ @"Size:", @6 ] ])
    {
      NSTextField *text = [[NSTextField alloc] initWithFrame:
        NSMakeRect(0, [[label objectAtIndex: 1] intValue], 56, 20)];

      [text setStringValue: [label objectAtIndex: 0]];
      [text setBezeled: NO];
      [text setDrawsBackground: NO];
      [text setEditable: NO];
      [choices addSubview: text];
    }
  [choices addSubview: kinds];
  [choices addSubview: sizes];
  [panel setTitle: @"New Disk"];
  [panel setAccessoryView: choices];
  [self kindChosen: nil];
  [NSApp activateIgnoringOtherApps: YES];
  if ([panel runModalForDirectory: [NSHomeDirectory()
        stringByAppendingPathComponent: @"Documents"]
                             file: @"Untitled"] != NSOKButton)
    {
      return;
    }

  BlueNewKind kind = (BlueNewKind)[kinds indexOfSelectedItem];
  NSString *chosen = [panel filename];
  NSString *title = [[chosen lastPathComponent] stringByDeletingPathExtension];
  NSString *name = [title stringByReplacingOccurrencesOfString: @":"
                                                    withString: @"-"];
  NSData *mac = [name dataUsingEncoding: NSMacOSRomanStringEncoding
                   allowLossyConversion: YES];
  char macName[28] = { 0 }, error[256] = "";

  memcpy(macName, [mac bytes], MIN([mac length], sizeof(macName) - 1));
  /* The adapters find a drive by the start of its file's name. */
  if (kind == BlueNewSCSI && ![title hasPrefix: @"HD"])
    {
      chosen = [[chosen stringByDeletingLastPathComponent]
        stringByAppendingPathComponent: [NSString stringWithUTF8String:
          BlueNewDiskSuggestedName(kind, [title UTF8String])]];
    }

  long long bytes = (long long)Sizes[[sizes indexOfSelectedItem]] * 1024 * 1024;

  if (!BlueNewDiskCreate([chosen fileSystemRepresentation], kind, bytes,
                         macName, error, sizeof(error)))
    {
      NSRunAlertPanel(@"The disk could not be made", @"%s", @"OK", nil, nil,
                      error);
      return;
    }
  chosen = [chosen stringByResolvingSymlinksInPath];
  AllowWrite(chosen, YES);
  if (media != nil || atStart)
    {
      [self open: chosen];
    }
  else
    {
      NSRunAlertPanel(@"New Disk", @"%@", @"OK", nil, nil,
        [NSString stringWithFormat: @"“%@” is ready.",
          [chosen lastPathComponent]]);
    }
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
  NSMenuItem *entry;

  /* The exported menu is looked over once more after this menu bar is gone. */
  [eject setAutoenablesItems: NO];
  if (media != nil || atStart)
    {
      entry = (NSMenuItem *)[menu addItemWithTitle: @"Open Disk Image..."
        action: @selector(choose:) keyEquivalent: @""];
      [entry setTarget: self];
    }
  entry = (NSMenuItem *)[menu addItemWithTitle: @"New Disk..."
    action: @selector(newDisk:) keyEquivalent: @""];
  [entry setTarget: self];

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

void BlueDiskImagesUse(BlueMedia *media, NSString *folder, BOOL attaches)
{
  [Images() setMedia: media folder: folder attaches: attaches];
}

void BlueDiskImagesChoose(void)
{
  [Images() choose: nil];
}

void BlueDiskImagesNew(void)
{
  [Images() newDisk: nil];
}

int BlueDiskImagesOpen(NSString *path)
{
  return [Images() open: path];
}

void BlueDiskImagesMenu(NSMenu *menu)
{
  [Images() menu: menu];
}
