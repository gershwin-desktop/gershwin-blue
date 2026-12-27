/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The backend for NeXT computers, around the Previous emulator. */

#import <AppKit/AppKit.h>
#import "BlueBackend.h"
#import "BlueQuiet.h"

/* Where Infinite Mac keeps them, pinned to what Blue was tried with. */
static NSString * const RomFolder = @"https://raw.githubusercontent.com/mihaip/"
  @"infinite-mac/176bc6cf402a937a32606e3d37883fcfe68fde34/src/Data/";
static NSString * const DiskFolder = @"https://github.com/mihaip/infinite-mac/"
  @"releases/download/next-disk-images-2025-08-14/";

/* Mac key codes; the emulator takes 127 for the power key. */
enum { ReturnKey = 36, PowerKey = 127 };

/* The machines, as Previous's own settings for each have them. */
typedef struct
{
  int type;             /* 0 NeXT Computer, 2 NeXTstation */
  BOOL turbo, colour;
  int cpu, mhz, fpu;
  int memory;           /* of each of the four banks, in MB */
  NSString *rom, *romSum;
  unsigned romSize;
} Machine;

@interface PreviousBackend : NSObject <BlueBackend>
@end

@implementation PreviousBackend
{
  const BlueEmuAPI *emu;
  NSString *system;
  BlueQuiet screenQuiet;
  BOOL separate;    /* each window of the guest's is one of the host's */
  int top;          /* and they sit this far down */
}

- (instancetype) init
{
  if ((self = [super init]))
    {
      emu = BlueEmuGetAPI();
      system = [[self systems] firstObject];
    }
  return self;
}

- (NSString *) name
{
  return @"Previous";
}

- (const BlueEmuAPI *) emulator
{
  return emu;
}

- (BOOL) showsWholeScreen
{
  return !separate;
}

/* The window server tells where windows are, not what is in the menus. */
- (BOOL) ownMenusOnly
{
  return YES;
}

/* "name" in "folder", for the guest or the emulator to read. */
static void Write(NSString *folder, NSString *name, NSString *text)
{
  [text writeToFile: [folder stringByAppendingPathComponent: name]
         atomically: YES encoding: NSUTF8StringEncoding error: NULL];
}

/*
 * Separate windows need a helper in the guest, which only the guest can
 * install: "setup-windows.sh" does, when run there once as root, and leaves
 * "separate-<system>" behind.  The helper writes the window server's list
 * into "folder" over NFS.
 */
- (void) prepareWindowsInFolder: (NSString *)folder shared: (NSString *)shared
{
  NSString *root = [shared hasSuffix: @"/"] ? shared
                     : [shared stringByAppendingString: @"/"];
  NSString *marker = [@"separate-" stringByAppendingString: system];

  separate = NO;
  top = 0;
  [[NSFileManager defaultManager] removeItemAtPath:
    [folder stringByAppendingPathComponent: @"windows.txt"] error: NULL];
  /* The guest has to be able to see the folder. */
  if (![folder hasPrefix: root])
    {
      return;
    }
  NSString *there = [@"/Net/nfs/" stringByAppendingString:
                      [folder substringFromIndex: [root length]]];

  Write(folder, @"setup-windows.sh", [NSString stringWithFormat:
    @"#!/bin/sh\n"
    @"# Sets up separate windows in this system; \"remove\" undoes it.\n"
    @"d=\"%@\"\n"
    @"if test \"$1\" = remove\nthen\n"
    @"  dremove loginwindow LoginHook\n"
    @"  rm -f /etc/blue-hook /etc/blue-windows /etc/blue-windows.ps \"$d/%@\"\n"
    @"  echo Removed. Restart the environment.\n  exit 0\nfi\n"
    @"cp \"$d/guest-hook.sh\" /etc/blue-hook || exit 1\n"
    @"cp \"$d/guest-windows.sh\" /etc/blue-windows || exit 1\n"
    @"cp \"$d/guest-windows.ps\" /etc/blue-windows.ps || exit 1\n"
    @"chmod 755 /etc/blue-hook /etc/blue-windows\n"
    @"dwrite loginwindow LoginHook /etc/blue-hook\n"
    @"echo > \"$d/%@\"\n"
    @"echo Done. Restart the environment.\n", there, marker, marker]);
  Write(folder, @"guest-hook.sh",
    @"#!/bin/sh\n"
    @"# Run by loginwindow at each login.\n"
    @"test -f /tmp/blue-windows.pid && kill `cat /tmp/blue-windows.pid`\n"
    @"/bin/sh /etc/blue-windows > /dev/null 2>&1 &\n"
    @"echo $! > /tmp/blue-windows.pid\n"
    @"exit 0\n");
  Write(folder, @"guest-windows.sh", [NSString stringWithFormat:
    /* A new pft each time, as one that stays holds its output back for tens
       of seconds; and only once a second, as the guest is otherwise too busy
       to follow the pointer. */
    @"#!/bin/sh\n"
    @"while true\ndo\n"
    @"  cd \"%@\" && /usr/bin/pft < /etc/blue-windows.ps > windows.new\n"
    @"  mv -f windows.new windows.txt\n"
    @"  sleep 1\n"
    @"done\n", there]);
  Write(folder, @"guest-windows.ps",
    @"save\n(BEGIN) ==\n/n 0 countscreenlist def\n"
    @"n array 0 screenlist {\n"
    @"  /w exch def\n  (W) print w ==\n"
    @"  w currentwindowbounds 4 array astore ==\n"
    @"  w currentwindowlevel ==\n  w currentowner ==\n"
    @"} forall\n(M) ==\n0 currentmouse 2 array astore ==\n"
    @"(DONE) ==\nflush\nrestore\nquit\n");

  separate = [[NSFileManager defaultManager] fileExistsAtPath:
               [folder stringByAppendingPathComponent: marker]];
  if (separate)
    {
      /* Below the menu bar, where the guest's own menus stay in reach. */
      top = (int)ceil([NSMenuView menuBarHeight]
                        / [[NSScreen mainScreen] userSpaceScaleFactor]);
    }
  Write(folder, @"windows.top", [NSString stringWithFormat: @"%d\n", top]);
}

- (NSArray *) systems
{
  return @[ @"NeXTSTEP 3.3", @"OPENSTEP 4.2", @"NeXTSTEP 2.1",
            @"NeXTSTEP 1.0a" ];
}

- (void) useSystem: (NSString *)chosen
{
  system = [chosen copy];
}

- (Machine) machine
{
  if ([system isEqualToString: @"NeXTSTEP 1.0a"])
    {
      return (Machine){ 0, NO, NO, 3, 25, 68882, 16, @"NeXT-Rev_1.0_v41.rom",
        @"bdccecc045c1af09d0962e02e30e737e8571a81ec6a4458be63d57189d79eb92",
        65536 };
    }
  if ([system isEqualToString: @"NeXTSTEP 2.1"])
    {
      return (Machine){ 2, NO, NO, 4, 25, 68040, 8, @"NeXT-Rev_2.5_v66.rom",
        @"1b753890b67095b73e104c939ddf62eca9e7d0aedde5108e3893b0ed9d8000a4",
        131072 };
    }
  return (Machine){ 2, YES, YES, 4, 40, 68040, 32, @"NeXT-Rev_3.3_v74.rom",
    @"d6d1bb6ec22eb7e8b5ce847012e46d026fea8088bade3a997f59076b86ae4ba2",
    131072 };
}

- (NSString *) disk
{
  return [system stringByAppendingPathExtension: @"dsk"];
}

/* The archive's name, what is in it, its checksum, size and size unpacked. */
- (NSArray *) image
{
  NSDictionary *images = @{
    @"NeXTSTEP 3.3": @[ @"NeXTSTEP.3.3.HD.dsk.zip", @"NeXTSTEP 3.3 HD.dsk",
      @"2004303bd965426dcf353352dadb06ad30f5ee05c79043fc936ce9bee3567f3c",
      @85990245, @"1.1 GB" ],
    @"OPENSTEP 4.2": @[ @"OPENSTEP.4.2.HD.dsk.zip", @"OPENSTEP 4.2 HD.dsk",
      @"16e5475dafdc36bfc56dbc17719e491a53312f5b8c4bf54079f8e4261dcbedee",
      @102151486, @"2 GB" ],
    @"NeXTSTEP 2.1": @[ @"NeXTStep.2.1.HD.dsk.zip", @"NeXTStep 2.1 HD.dsk",
      @"5d6b6047e2213c56fdbfccecf3b57eccd3a296a331cf4ff8579f12c150551629",
      @91829795, @"2 GB" ],
    @"NeXTSTEP 1.0a": @[ @"NeXTStep.1.0a.HD.dsk.zip", @"NeXTStep 1.0a HD.dsk",
      @"9e4cba9b46fbea4ce1555383ab924f984fa1607bdc9f3fcf12d605dc21414e0d",
      @69729064, @"1 GB" ] };

  return [images objectForKey: system];
}

- (NSArray *) downloads
{
  Machine m = [self machine];
  NSArray *image = [self image];

  return @[
    @{ @"file": m.rom, @"what": @"machine's ROM",
       @"url": [RomFolder stringByAppendingString: m.rom],
       @"sha256": m.romSum, @"size": @(m.romSize) },
    @{ @"file": [self disk], @"what": [system stringByAppendingString: @" disk"],
       @"url": [DiskFolder stringByAppendingString: [image objectAtIndex: 0]],
       @"sha256": [image objectAtIndex: 2], @"size": [image objectAtIndex: 3],
       @"member": [image objectAtIndex: 1] } ];
}

- (NSString *) downloadQuestion
{
  NSArray *image = [self image];

  return [NSString stringWithFormat:
    @"It needs a ROM and a %@ disk, which are not on this computer. Blue "
    @"can download them from Infinite Mac (about %d MB, %@ once unpacked).",
    system, (int)([[image objectAtIndex: 3] intValue] / 1000000),
    [image objectAtIndex: 4]];
}

/*
 * The guest has no way to take a disk from Blue while it runs, so the images
 * in the Disks folder are attached when it starts: CD images to a CD-ROM drive
 * each, read-only, floppy images of a PC or NeXT size to the floppy drive of a
 * NeXTstation, and others as further SCSI disks, which the guest can write to
 * when the file may be written.  "scsi" gets the lines for the [HardDisk]
 * section, "floppy" those for [Floppy].
 */
- (void) attach: (NSString *)disks scsi: (NSMutableString *)scsi
         floppy: (NSMutableString *)floppy
{
  NSFileManager *files = [NSFileManager defaultManager];
  int target = 1;               /* 0 is the system disk */

  [files createDirectoryAtPath: disks withIntermediateDirectories: YES
                    attributes: nil error: NULL];
  for (NSString *name in [[files contentsOfDirectoryAtPath: disks error: NULL]
                           sortedArrayUsingSelector: @selector(compare:)])
    {
      NSString *path = [disks stringByAppendingPathComponent: name];
      NSString *kind = [[name pathExtension] lowercaseString];
      /* What it is, also when it is a link to somewhere else. */
      NSDictionary *file = [files attributesOfItemAtPath:
        [path stringByResolvingSymlinksInPath] error: NULL];
      unsigned long long size = [file fileSize];
      BOOL cd = [@[ @"iso", @"cdr", @"toast" ] containsObject: kind];
      BOOL image = cd || [@[ @"dsk", @"img", @"ima", @"flp", @"floppy",
                             @"hd", @"hda", @"hdd", @"hfv", @"raw" ]
                           containsObject: kind];

      /* The settings are one line each. */
      if ([name hasPrefix: @"."] || !image || size == 0
          || ![[file fileType] isEqualToString: NSFileTypeRegular]
          || [path rangeOfCharacterFromSet:
               [NSCharacterSet newlineCharacterSet]].location != NSNotFound)
        {
          continue;
        }
      if (!cd && (size == 737280 || size == 1474560 || size == 2949120))
        {
          if ([self machine].type != 2 || [floppy length] > 0)
            {
              NSLog(@"Blue: no floppy drive for %@", name);
              continue;
            }
          [floppy appendFormat: @"szImageName0 = %@\nbDriveConnected0 = TRUE\n"
            @"bDiskInserted0 = TRUE\nbWriteProtected0 = %@\n", path,
            [files isWritableFileAtPath: path] ? @"FALSE" : @"TRUE"];
        }
      else if (target > 6)
        {
          NSLog(@"Blue: no SCSI address is left for %@", name);
          continue;
        }
      else
        {
          [scsi appendFormat: @"szImageName%d = %@\nnDeviceType%d = %d\n"
            @"bDiskInserted%d = TRUE\nbWriteProtected%d = %@\n",
            target, path, target, cd ? 2 : 1, target, target,
            cd || ![files isWritableFileAtPath: path] ? @"TRUE" : @"FALSE"];
          target++;
        }
      NSLog(@"Blue: attaching %@", name);
    }
}

- (BOOL) attachesDisksFolder
{
  return YES;
}

- (NSString *) startInFolder: (NSString *)folder shared: (NSString *)shared
                      drives: (NSArray *)drives screen: (NSSize)screen
{
  Machine m = [self machine];
  NSString *rom = [folder stringByAppendingPathComponent: m.rom];
  NSMutableString *scsi = [NSMutableString string];
  NSMutableString *floppy = [NSMutableString string];

  [self attach: [folder stringByAppendingPathComponent: @"Disks"]
          scsi: scsi floppy: floppy];
  NSString *cfg = [NSString stringWithFormat:
    @"[ConfigDialog]\nbShowConfigDialogAtStartup = FALSE\n"
    @"[Screen]\nnMonitorType = 0\nbShowStatusbar = FALSE\n"
    @"[Sound]\nbEnableMicrophone = FALSE\nbEnableSound = TRUE\n"
    @"[Memory]\nnMemoryBankSize0 = %d\nnMemoryBankSize1 = %d\n"
    @"nMemoryBankSize2 = %d\nnMemoryBankSize3 = %d\n"
    @"[Boot]\nnBootDevice = 1\nbEnableDRAMTest = FALSE\n"
    @"bEnableSoundTest = FALSE\nbEnableSCSITest = FALSE\n"
    @"bVerbose = FALSE\nbVisible = FALSE\n"
    @"[HardDisk]\nszImageName0 = %@\nnDeviceType0 = 1\n"
    @"bDiskInserted0 = TRUE\nbWriteProtected0 = FALSE\n%@"
    @"[Floppy]\n%@"
    /* The guest mounts "shared" over NFS from the server "nfs". */
    @"[Ethernet]\nbEthernetConnected = TRUE\nnHostInterface = 0\n"
    @"szNFSPathName0 = %@\nszNFSHostName0 = nfs\n"
    @"[ROM]\nszRom030FileName = %@\nszRom040FileName = %@\n"
    @"szRomTurboFileName = %@\n"
    @"[Printer]\nbPrinterConnected = FALSE\nszPrintToFileName = %@\n"
    @"[System]\nnMachineType = %d\nbColor = %@\nbTurbo = %@\n"
    @"bNBIC = %@\nnSCSI = %@\nnRTC = %@\nnCpuLevel = %d\nnCpuFreq = %d\n"
    /* Realtime is Previous's "variable speed": programs run as fast as the
       host can, not held to the machine's clock. */
    @"bCompatibleCpu = TRUE\nbRealtime = TRUE\nnDSPType = 2\n"
    @"bDSPMemoryExpansion = %@\nn_FPUType = %d\nbCompatibleFPU = TRUE\n"
    @"bMMU = TRUE\n"
    @"[Dimension]\nbEnabled0 = FALSE\nbEnabled1 = FALSE\n"
    @"bEnabled2 = FALSE\n",
    m.memory, m.memory, m.memory, m.memory,
    [folder stringByAppendingPathComponent: [self disk]],
    scsi, floppy,
    shared, rom, rom, rom, folder,
    m.type, m.colour ? @"TRUE" : @"FALSE", m.turbo ? @"TRUE" : @"FALSE",
    m.type == 0 ? @"TRUE" : @"FALSE", m.type == 0 ? @"FALSE" : @"TRUE",
    m.turbo ? @"TRUE" : @"FALSE", m.cpu, m.mhz,
    m.type == 0 ? @"FALSE" : @"TRUE", m.fpu];

  if (![cfg writeToFile: [folder stringByAppendingPathComponent: @"previous.cfg"]
             atomically: YES encoding: NSUTF8StringEncoding error: NULL])
    {
      return @"Blue could not write the emulator's settings.";
    }
  [self prepareWindowsInFolder: folder shared: shared];
  if (!emu->Start([folder fileSystemRepresentation]))
    {
      return @"The emulator could not be started.";
    }
  return nil;
}

/* Previous's NFS server keeps to BlueReach.h (patches/). */
- (BOOL) sharesRoot
{
  return YES;
}

/* Whether something is drawn in the top corner of the screen on that side,
   which stays one plain colour for as long as the machine is starting. */
- (BOOL) drawnAt: (BOOL)right
{
  enum { Tile = 64 };
  int width = 0, height = 0, other = 0;

  emu->Lock();
  const uint32_t *screen = emu->Screen(&width, &height);
  if (screen != NULL && width > 4 * Tile && height > Tile)
    {
      uint32_t plain = screen[width * (Tile / 2) + width / 2];
      int left = right ? width - Tile : 0;

      for (int y = 0; y < Tile; y++)
        {
          for (int x = left; x < left + Tile; x++)
            {
              other += screen[width * y + x] != plain;
            }
        }
    }
  emu->Unlock();
  return other > Tile * Tile / 8;
}

/* Once the workspace's menu and Dock are both there and drawn.  A screen that
   has long held still without them is asking something, and has to be seen to
   be answered; one release holds still for 45 seconds while it starts. */
- (BOOL) booted
{
  NSTimeInterval quiet = BlueScreenQuiet(emu, &screenQuiet);

  return emu->Serial() > 0
    && ((quiet >= 1.5 && [self drawnAt: NO] && [self drawnAt: YES])
        || quiet >= 90);
}

- (void) tap: (int)key
{
  emu->Key(key, 1);
  [NSThread sleepForTimeInterval: 0.2];
  emu->Key(key, 0);
}

- (void) shutDown
{
  if (!emu->Running())
    {
      return;
    }
  emu->SetPaused(0);
  /* The power key brings up the system's panel that asks whether to. */
  [self tap: PowerKey];
  [NSThread sleepForTimeInterval: 3.0];
  if ([system isEqualToString: @"NeXTSTEP 1.0a"])
    {
      /* There Return cancels, so "Power Off" has to be clicked. */
      emu->MouseMove(611, 348 + top);
      emu->MouseButton(1);
      [NSThread sleepForTimeInterval: 0.2];
      emu->MouseButton(0);
    }
  else
    {
      [self tap: ReturnKey];
    }
  for (int i = 0; i < 600 && emu->Running(); i++)
    {
      [NSThread sleepForTimeInterval: 0.1];
    }
  NSLog(@"Blue: the guest %@", emu->Running() ? @"did not shut down" : @"has shut down");
}
@end
