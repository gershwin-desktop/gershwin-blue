/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueLibrary.h"
#import "BluePreferences.h"

#import "BlueBackends.h"
#import "BlueCollections.h"
#import "BlueDiskImages.h"
#import "BlueFiles.h"
#import "BlueWindows.h"

static NSString * const AskedDefault = @"BlueLibraryAllowed";
static NSString * const ArchiveDefault = @"BlueArchiveAllowed";

static uint32_t Peek(uint32_t address, int bytes)
{
  uint8_t p[4] = { 0 };
  uint32_t v = 0;

  if (!blueEmu->Peek(address, p, bytes))
    {
      return 0;
    }
  for (int i = 0; i < bytes; i++)
    {
      v = (v << 8) | p[i];
    }
  return v;
}

/* The names of the guest's mounted volumes, as MacRoman paths, from its queue
   of volume control blocks. */
static NSMutableArray *Volumes(void)
{
  NSMutableArray *names = [NSMutableArray array];
  uint32_t block = Peek(0x358, 4);

  for (int i = 0; i < 32 && block != 0 && block != 0xffffffff; i++)
    {
      char name[30] = { 0 };

      if (blueEmu->Peek(block + 44, name, 28) && name[0] > 0 && name[0] <= 27)
        {
          [names addObject: [NSData dataWithBytes: name + 1
                                           length: (uint8_t)name[0]]];
        }
      block = Peek(block, 4);
    }
  return names;
}

/* The library disk's volume, known by its name also when it was in from the
   start. */
static NSData *LibraryVolume(void)
{
  for (NSData *name in Volumes())
    {
      if ([name length] >= 11 && memcmp([name bytes], "Infinite HD", 11) == 0)
        {
          return name;
        }
    }
  return nil;
}

NSArray *BlueLibraryVolumeNames(void)
{
  NSMutableArray *names = [NSMutableArray array];

  for (NSData *name in Volumes())
    {
      NSString *s = [[NSString alloc] initWithData: name
                                          encoding: NSMacOSRomanStringEncoding];

      [names addObject: s ?: @"?"];
    }
  return names;
}

/* The path of a whole volume is its name and a colon. */
static void OpenVolume(NSData *name)
{
  NSMutableData *path = [name mutableCopy];

  [path appendBytes: ":" length: 2];
  blueEmu->Open([path bytes]);
}

void BlueLibraryOpenVolume(NSString *name)
{
  OpenVolume([name dataUsingEncoding: NSMacOSRomanStringEncoding]);
}

@implementation BlueLibrary
{
  BlueMedia *media;
  NSWindow *window;
  NSButton *hd;
  NSSearchField *search;
  NSTableView *table;
  NSTextField *status;
  NSArray *items;
  NSArray *shown;
  NSArray *before;
  NSTimer *arrival;
  NSString *arriving;
  int waited;
  NSButton *action;
  /* The guest's name for each disk that has mounted, as MacRoman. */
  NSMutableDictionary *names;
  NSData *ejecting;
  NSTimer *ejection;
  int step;
  BlueCollections *collections;
  NSPopUpButton *source;
  NSArray *sets;        /* the collection's uploads, while one is listed */
  int request;          /* tells the answer to the last question */
  NSTimer *progress;
  BOOL busy;
}

- (instancetype) initWithMedia: (BlueMedia *)m
{
  if ((self = [super init]))
    {
      media = m;
      names = [NSMutableDictionary dictionary];
      collections = [[BlueCollections alloc] initWithFolder:
        [[[media caches] stringByDeletingLastPathComponent]
          stringByAppendingPathComponent: @"collections"]];
    }
  return self;
}

- (void) build
{
  window = [[NSWindow alloc] initWithContentRect: NSMakeRect(0, 0, 520, 488)
    styleMask: NSTitledWindowMask | NSClosableWindowMask
      backing: NSBackingStoreBuffered defer: NO];
  [window setTitle: @"Disks and CDs"];
  [window setReleasedWhenClosed: NO];
  [window setLevel: NSFloatingWindowLevel];
  NSView *view = [window contentView];

  source = [[BluePopUp alloc] initWithFrame: NSMakeRect(20, 452, 370, 22)
                                      pullsDown: NO];
  [source addItemsWithTitles: @[ @"Infinite Mac",
    @"Shareware CDs on archive.org", @"Garden collections on archive.org" ]];
  [source setTarget: self];
  [source setAction: @selector(chosen:)];
  [view addSubview: source];

  NSButton *reload = [[NSButton alloc]
                       initWithFrame: NSMakeRect(400, 451, 100, 24)];
  [reload setTitle: @"Reload"];
  [reload setTarget: self];
  [reload setAction: @selector(reload:)];
  [view addSubview: reload];

  hd = [[NSButton alloc] initWithFrame: NSMakeRect(20, 420, 480, 24)];
  [hd setButtonType: NSSwitchButton];
  [hd setTitle: @"Infinite HD, a disk full of software"];
  [hd setTarget: self];
  [hd setAction: @selector(hd:)];
  [view addSubview: hd];

  search = [[NSSearchField alloc] initWithFrame: NSMakeRect(20, 386, 480, 24)];
  [search setTarget: self];
  [search setAction: @selector(search:)];
  [view addSubview: search];

  NSScrollView *scroll = [[NSScrollView alloc]
    initWithFrame: NSMakeRect(20, 92, 480, 284)];
  table = [[NSTableView alloc] initWithFrame: [[scroll contentView] bounds]];
  for (NSArray *c in @[ @[ @"title", @"CD or floppy", @340 ],
                        @[ @"category", @"Category", @120 ] ])
    {
      NSTableColumn *column = [[NSTableColumn alloc]
        initWithIdentifier: [c objectAtIndex: 0]];

      [[column headerCell] setStringValue: [c objectAtIndex: 1]];
      [column setWidth: [[c objectAtIndex: 2] doubleValue]];
      [column setEditable: NO];
      [table addTableColumn: column];
    }
  [table setDataSource: (id)self];
  [table setTarget: self];
  [table setDoubleAction: @selector(open:)];
  [table setDelegate: (id)self];
  [scroll setDocumentView: table];
  [scroll setHasVerticalScroller: YES];
  [view addSubview: scroll];

  status = [[NSTextField alloc] initWithFrame: NSMakeRect(20, 54, 370, 22)];
  [status setBezeled: NO];
  [status setDrawsBackground: NO];
  [status setEditable: NO];
  [view addSubview: status];

  action = [[NSButton alloc] initWithFrame: NSMakeRect(400, 52, 100, 24)];
  [action setTitle: @"Insert"];
  [action setTarget: self];
  [action setAction: @selector(act:)];
  [view addSubview: action];
  /* Images on this computer. */
  NSButton *open = [[NSButton alloc] initWithFrame: NSMakeRect(20, 16, 160, 24)];
  [open setTitle: @"Open Disk Image..."];
  [open setTarget: self];
  [open setAction: @selector(openImage:)];
  [view addSubview: open];

  NSButton *fresh = [[NSButton alloc]
                      initWithFrame: NSMakeRect(188, 16, 120, 24)];
  [fresh setTitle: @"New Disk..."];
  [fresh setTarget: self];
  [fresh setAction: @selector(newImage:)];
  [view addSubview: fresh];
  [window center];
}

- (void) openImage: (id)sender
{
  BlueDiskImagesChoose();
}

- (void) newImage: (id)sender
{
  BlueDiskImagesNew();
}

- (void) show
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

  [NSApp activateIgnoringOtherApps: YES];
  if (![defaults boolForKey: AskedDefault])
    {
      if (NSRunAlertPanel(@"Use Infinite Mac's library?",
            @"Blue can list and use the disks and CDs of Infinite Mac, a "
            @"third-party web archive, and of the places it links to. What "
            @"the environment reads from them is downloaded as it goes.",
            @"Continue", @"Cancel", nil) != NSAlertDefaultReturn)
        {
          return;
        }
      [defaults setBool: YES forKey: AskedDefault];
    }
  if (window == nil)
    {
      [self build];
    }
  [hd setState: [defaults boolForKey: BlueInfiniteHDDefault]
                  ? NSOnState : NSOffState];
  BlueStandApart(window);
  [window makeKeyAndOrderFront: nil];
  if (items == nil)
    {
      [status setStringValue: @"Fetching the list..."];
      [self source: nil];
    }
}

/* Lets the pop-up close before anything comes up. */
- (void) chosen: (id)sender
{
  [self performSelector: @selector(source:) withObject: sender afterDelay: 0];
}

/* The lists are kept; this asks the web for them again. */
- (void) reload: (id)sender
{
  [media reloadCatalog];
  [collections reload];
  [self source: nil];
}

/* Asks for the list of the chosen source. */
- (void) source: (id)sender
{
  NSInteger which = [source indexOfSelectedItem];
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  __weak BlueLibrary *weakSelf = self;
  int asked = ++request;

  if (which != 0 && ![defaults boolForKey: ArchiveDefault])
    {
      if (NSRunAlertPanel(@"Use collections on archive.org?",
            @"Anyone can upload there. What these collections hold has not "
            @"been checked, for rights or otherwise, and some of it is "
            @"commercial software still under copyright.",
            @"Continue", @"Cancel", nil) != NSAlertDefaultReturn)
        {
          [source selectItemAtIndex: 0];
          which = 0;
        }
      else
        {
          [defaults setBool: YES forKey: ArchiveDefault];
        }
    }
  sets = nil;
  items = nil;
  [self search: nil];
  [[[table tableColumnWithIdentifier: @"category"] headerCell]
    setStringValue: which == 0 ? @"Category" : @"Size"];
  [[[table tableColumnWithIdentifier: @"title"] headerCell]
    setStringValue: which == 0 ? @"CD or floppy"
      : which == BlueShareware ? @"CD" : @"Collection"];
  [[table headerView] setNeedsDisplay: YES];
  [status setStringValue: @"Fetching the list..."];
  void (^answer)(NSArray *, NSString *) = ^(NSArray *list, NSString *error) {
    [weakSelf listed: list error: error request: asked];
  };
  if (which == 0)
    {
      [media catalog: answer];
    }
  else
    {
      [collections list: (int)which done: answer];
    }
}

- (void) listed: (NSArray *)list error: (NSString *)error
        request: (int)asked
{
  if (asked != request)
    {
      return;
    }
  items = list;
  [status setStringValue: error ?: @""];
  [self search: nil];
}

- (void) search: (id)sender
{
  NSString *text = [search stringValue];
  NSMutableArray *found = [NSMutableArray array];

  for (NSDictionary *item in items)
    {
      if (![text length]
          || [[item objectForKey: @"title"] rangeOfString: text
               options: NSCaseInsensitiveSearch].location != NSNotFound
          || [[item objectForKey: @"category"] rangeOfString: text
               options: NSCaseInsensitiveSearch].location != NSNotFound)
        {
          [found addObject: item];
        }
    }
  shown = found;
  [table reloadData];
  [self label];
}

- (NSInteger) numberOfRowsInTableView: (NSTableView *)view
{
  return [shown count];
}

- (id) tableView: (NSTableView *)view
  objectValueForTableColumn: (NSTableColumn *)column row: (NSInteger)row
{
  return [[shown objectAtIndex: row] objectForKey: [column identifier]];
}

- (NSDictionary *) selected
{
  NSInteger row = [table selectedRow];

  return row < 0 || row >= (NSInteger)[shown count]
    ? nil : [shown objectAtIndex: row];
}

/* The button ejects a disk that is in a drive. */
- (void) label
{
  NSDictionary *item = [self selected];

  NSString *type = [item objectForKey: @"type"];

  [action setTitle: busy ? @"Stop"
    : [type isEqualToString: @"set"] || [type isEqualToString: @"back"]
      ? @"Open"
    : item && [media driveHolding: item] ? @"Eject" : @"Insert"];
}

- (void) tableViewSelectionDidChange: (NSNotification *)notification
{
  [self label];
}

/* The guest's desktop, where a new disk's icon appears, is not on screen:
   open the disk's window when it has been mounted. */
- (void) awaitVolume: (NSString *)title
{
  arriving = title;
  [arrival invalidate];
  before = Volumes();
  waited = 0;
  arrival = [NSTimer scheduledTimerWithTimeInterval: 0.5 target: self
    selector: @selector(arrived:) userInfo: nil repeats: YES];
}

- (void) arrived: (NSTimer *)timer
{
  for (NSData *name in Volumes())
    {
      if (![before containsObject: name])
        {
          OpenVolume(name);
          [names setObject: name forKey: arriving];
          [timer invalidate];
          [status setStringValue:
            [NSString stringWithFormat: @"Inserted %@.", arriving]];
          [self label];
          return;
        }
    }
  /* A slow server can take minutes; say that it is still being tried. */
  if (++waited > 1200)
    {
      [timer invalidate];
      [status setStringValue: @"The environment could not read that disk."];
    }
  else if (waited >= 6)
    {
      [status setStringValue: [NSString stringWithFormat:
        waited < 40 ? @"Reading the disk... %d s"
                    : @"The server is slow. Still trying... %d s",
        waited / 2]];
    }
}

- (void) insert: (id)sender
{
  NSDictionary *item = [self selected];

  if (item == nil || [media driveHolding: item] != nil)
    {
      return;
    }
  [self put: item];
}

- (void) put: (NSDictionary *)item
{
  [self awaitVolume: [item objectForKey: @"title"]];
  NSString *error = [media insert: item];

  if (error != nil)
    {
      [arrival invalidate];
    }
  [status setStringValue: error ?: [NSString stringWithFormat:
    @"Reading %@...", [item objectForKey: @"title"]]];
  [self label];
}

/* The first window that is not a palette. */
static BOOL FrontWindowIs(NSData *title)
{
  BlueEmuWindow windows[64];
  int n = blueEmu->Windows(windows, 64);

  for (int i = 0; i < n; i++)
    {
      if (!windows[i].floating)
        {
          return windows[i].hilited && strlen(windows[i].title) == [title length]
            && memcmp(windows[i].title, [title bytes], [title length]) == 0;
        }
    }
  return NO;
}

static void CommandKey(int code)
{
  blueEmu->Key(0x37, 1);
  blueEmu->Key(code, 1);
  blueEmu->Key(code, 0);
  blueEmu->Key(0x37, 0);
}

/* Has the Finder put the disk away, so that the guest writes out what it
   holds first.  Its icon is on the desktop, which is not on screen: open the
   disk's window, go up from it, which selects the icon, and Put Away.  No key
   is sent until that window is the front one. */
- (void) eject: (NSData *)name drive: (NSString *)drive
{
  NSMutableData *path = [name mutableCopy];

  if (name == nil || ![Volumes() containsObject: name])
    {
      /* Nothing is mounted, so nothing is lost. */
      [[NSFileManager defaultManager] removeItemAtPath: drive error: NULL];
      [status setStringValue: @"Ejected."];
      [self label];
      return;
    }
  [path appendBytes: ":" length: 2];
  blueEmu->Open([path bytes]);
  ejecting = name;
  step = waited = 0;
  [status setStringValue: @"Ejecting..."];
  [ejection invalidate];
  ejection = [NSTimer scheduledTimerWithTimeInterval: 0.5 target: self
    selector: @selector(ejectStep:) userInfo: nil repeats: YES];
}

- (void) ejectStep: (NSTimer *)timer
{
  if (step == 0 && FrontWindowIs(ejecting))
    {
      CommandKey(0x3e);              /* Up arrow */
      step = 1;
    }
  else if (step == 1)
    {
      CommandKey(0x10);              /* Y */
      step = 2;
    }
  else if (step == 2 && ![Volumes() containsObject: ejecting])
    {
      [timer invalidate];
      [status setStringValue: @"Ejected."];
      [self label];
      return;
    }
  if (++waited > 20)
    {
      [timer invalidate];
      [status setStringValue:
        @"It could not be ejected. Something on it may still be open."];
    }
}

/* Shows the files of one upload, and the way back. */
- (void) openSet: (NSDictionary *)set
{
  __weak BlueLibrary *weakSelf = self;
  int asked = ++request;
  NSArray *back = sets ?: items;

  [status setStringValue: @"Fetching the list..."];
  [collections filesOf: set done: ^(NSArray *list, NSString *error) {
      [weakSelf files: list error: error back: back request: asked];
    }];
}

- (void) files: (NSArray *)list error: (NSString *)error
          back: (NSArray *)back request: (int)asked
{
  if (asked != request || list == nil)
    {
      [status setStringValue: error ?: @""];
      return;
    }
  sets = back;
  items = [@[ @{ @"type": @"back", @"title": @"\u2190 All collections",
                 @"category": @"" } ] arrayByAddingObjectsFromArray: list];
  [search setStringValue: @""];
  [status setStringValue: @""];
  [self search: nil];
}

/* An item of a collection is looked up, asked about if it has to be fetched
   whole, and then inserted. */
- (void) choose: (NSMutableDictionary *)item
{
  __weak BlueLibrary *weakSelf = self;

  busy = YES;
  [self label];
  [status setStringValue: @"Looking..."];
  [collections look: item done: ^(NSString *error) {
      [weakSelf looked: item error: error];
    }];
}

- (void) idle: (NSString *)text
{
  busy = NO;
  [progress invalidate];
  [status setStringValue: text];
  [self label];
}

- (void) looked: (NSMutableDictionary *)item error: (NSString *)error
{
  if (error != nil || [media driveHolding: item] != nil)
    {
      [self idle: error ?: @"That disk is already in a drive."];
      return;
    }
  NSDictionary *here = [collections kept: item caches: [media caches]
                                  shared: BlueFilesSharedFolder()];

  if (here != nil)
    {
      [self disks: [here objectForKey: @"disks"] of: item
             note: [here objectForKey: @"note"] error: nil];
      return;
    }
  if ([[item objectForKey: @"whole"] boolValue]
      && NSRunAlertPanel(@"Download this file?",
           @"\"%@\" cannot be read in pieces. All of it, %.1f MB, has to be "
           @"downloaded.", @"Download", @"Cancel", nil,
           [item objectForKey: @"file"],
           [[item objectForKey: @"size"] longLongValue] / 1e6)
         != NSAlertDefaultReturn)
    {
      [self idle: @""];
      return;
    }
  if ([[item objectForKey: @"whole"] boolValue])
    {
      [status setStringValue: @"Downloading..."];
      progress = [NSTimer scheduledTimerWithTimeInterval: 1 target: self
        selector: @selector(progress:) userInfo: item repeats: YES];
    }
  __weak BlueLibrary *weakSelf = self;
  [collections disks: item caches: [media caches]
    shared: BlueFilesImportFolder()
    done: ^(NSArray *disks, NSString *note, NSString *failed) {
      [weakSelf disks: disks of: item note: note error: failed];
    }];
}

- (void) progress: (NSTimer *)timer
{
  long long size = [[[timer userInfo] objectForKey: @"size"] longLongValue];

  if (size > 0)
    {
      [status setStringValue: [NSString stringWithFormat: @"Downloading: %lld%%",
        MIN(100, [collections received] * 100 / size)]];
    }
}

- (void) disks: (NSArray *)disks of: (NSMutableDictionary *)item
          note: (NSString *)note error: (NSString *)error
{
  [self idle: error ?: note ?: @""];
  for (NSDictionary *disk in disks)
    {
      /* So that the listed item knows its disk is in. */
      [item setObject: [disk objectForKey: @"cache"] forKey: @"cache"];
      NSString *title = [item objectForKey: @"title"];
      NSMutableDictionary *one = [NSMutableDictionary
        dictionaryWithDictionary: disk];

      [one setObject: title forKey: @"title"];
      [self put: one];
    }
  if ([disks count] && [note length])
    {
      [status setStringValue: note];
    }
  [self label];
}

- (void) open: (id)sender
{
  NSDictionary *item = [self selected];
  NSString *type = [item objectForKey: @"type"];

  if (busy || item == nil)
    {
      return;
    }
  if ([type isEqualToString: @"set"])
    {
      [self openSet: item];
    }
  else if ([type isEqualToString: @"back"])
    {
      ++request;
      items = sets;
      sets = nil;
      [search setStringValue: @""];
      [self search: nil];
    }
  else if (type != nil)
    {
      if ([media driveHolding: item] == nil)
        {
          [self choose: (NSMutableDictionary *)item];
        }
    }
  else
    {
      [self insert: sender];
    }
}

- (void) act: (id)sender
{
  NSDictionary *item = [self selected];
  NSString *drive = item ? [media driveHolding: item] : nil;

  if (busy)
    {
      [collections stop];
      return;
    }
  if (drive == nil)
    {
      [self open: sender];
      return;
    }
  [arrival invalidate];
  [self eject: [names objectForKey: [item objectForKey: @"title"]]
        drive: drive];
}

- (void) fetched: (NSString *)error
{
  [status setStringValue: error ?: @"Reading Infinite HD..."];
  if (error == nil)
    {
      [self awaitVolume: @"Infinite HD"];
    }
}

- (void) hd: (id)sender
{
  BOOL on = [hd state] == NSOnState;
  NSString *drive = [media driveHolding: nil];

  [[NSUserDefaults standardUserDefaults] setBool: on
                                          forKey: BlueInfiniteHDDefault];
  if (!on)
    {
      if (drive != nil)
        {
          [self eject: LibraryVolume() drive: drive];
        }
      return;
    }
  if (drive != nil)
    {
      return;
    }
  [status setStringValue: @"Fetching Infinite HD..."];
  __weak BlueLibrary *weakSelf = self;
  [media insertInfiniteHD: ^(NSString *error) {
      [weakSelf fetched: error];
    }];
}
@end
