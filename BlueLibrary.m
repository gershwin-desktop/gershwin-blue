/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import "BlueLibrary.h"

#import "BlueBackends.h"
#import "BlueWindows.h"

static NSString * const AskedDefault = @"BlueLibraryAllowed";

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
}

- (instancetype) initWithMedia: (BlueMedia *)m
{
  if ((self = [super init]))
    {
      media = m;
      names = [NSMutableDictionary dictionary];
    }
  return self;
}

- (void) build
{
  window = [[NSWindow alloc] initWithContentRect: NSMakeRect(0, 0, 520, 420)
    styleMask: NSTitledWindowMask | NSClosableWindowMask
      backing: NSBackingStoreBuffered defer: NO];
  [window setTitle: @"Disks and CDs"];
  [window setReleasedWhenClosed: NO];
  [window setLevel: NSFloatingWindowLevel];
  NSView *view = [window contentView];

  hd = [[NSButton alloc] initWithFrame: NSMakeRect(20, 384, 480, 24)];
  [hd setButtonType: NSSwitchButton];
  [hd setTitle: @"Infinite HD, a disk full of software"];
  [hd setTarget: self];
  [hd setAction: @selector(hd:)];
  [view addSubview: hd];

  search = [[NSSearchField alloc] initWithFrame: NSMakeRect(20, 350, 480, 24)];
  [search setTarget: self];
  [search setAction: @selector(search:)];
  [view addSubview: search];

  NSScrollView *scroll = [[NSScrollView alloc]
    initWithFrame: NSMakeRect(20, 56, 480, 284)];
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
  [table setDoubleAction: @selector(insert:)];
  [table setDelegate: (id)self];
  [scroll setDocumentView: table];
  [scroll setHasVerticalScroller: YES];
  [view addSubview: scroll];

  status = [[NSTextField alloc] initWithFrame: NSMakeRect(20, 18, 370, 22)];
  [status setBezeled: NO];
  [status setDrawsBackground: NO];
  [status setEditable: NO];
  [view addSubview: status];

  action = [[NSButton alloc] initWithFrame: NSMakeRect(400, 16, 100, 24)];
  [action setTitle: @"Insert"];
  [action setTarget: self];
  [action setAction: @selector(act:)];
  [view addSubview: action];
  [window center];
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
      __weak BlueLibrary *weakSelf = self;
      [media catalog: ^(NSArray *list, NSString *error) {
          [weakSelf listed: list error: error];
        }];
    }
}

- (void) listed: (NSArray *)list error: (NSString *)error
{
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

  [action setTitle: item && [media driveHolding: item] ? @"Eject" : @"Insert"];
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
          NSMutableData *path = [name mutableCopy];

          [path appendBytes: ":" length: 2];
          blueEmu->Open([path bytes]);
          [names setObject: name forKey: arriving];
          [timer invalidate];
          [self label];
          return;
        }
    }
  if (++waited > 120)
    {
      [timer invalidate];
      [status setStringValue: @"The environment could not read that disk."];
    }
}

- (void) insert: (id)sender
{
  NSDictionary *item = [self selected];

  if (item == nil || [media driveHolding: item] != nil)
    {
      return;
    }
  [self awaitVolume: [item objectForKey: @"title"]];
  NSString *error = [media insert: item];

  if (error != nil)
    {
      [arrival invalidate];
    }
  [status setStringValue: error ?: [NSString stringWithFormat:
    @"Inserted %@.", [item objectForKey: @"title"]]];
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

- (void) act: (id)sender
{
  NSDictionary *item = [self selected];
  NSString *drive = item ? [media driveHolding: item] : nil;

  if (drive == nil)
    {
      [self insert: sender];
      return;
    }
  [arrival invalidate];
  [self eject: [names objectForKey: [item objectForKey: @"title"]]
        drive: drive];
}

- (void) fetched: (NSString *)error
{
  [status setStringValue: error ?: @"Inserted Infinite HD."];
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
