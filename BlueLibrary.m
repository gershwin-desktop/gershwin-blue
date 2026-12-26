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
  int waited;
}

- (instancetype) initWithMedia: (BlueMedia *)m
{
  if ((self = [super init]))
    {
      media = m;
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
  [scroll setDocumentView: table];
  [scroll setHasVerticalScroller: YES];
  [view addSubview: scroll];

  status = [[NSTextField alloc] initWithFrame: NSMakeRect(20, 18, 370, 22)];
  [status setBezeled: NO];
  [status setDrawsBackground: NO];
  [status setEditable: NO];
  [view addSubview: status];

  NSButton *insert = [[NSButton alloc]
    initWithFrame: NSMakeRect(400, 16, 100, 24)];
  [insert setTitle: @"Insert"];
  [insert setTarget: self];
  [insert setAction: @selector(insert:)];
  [view addSubview: insert];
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

/* The guest's desktop, where a new disk's icon appears, is not on screen:
   open the disk's window when it has been mounted. */
- (void) awaitVolume
{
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
          [timer invalidate];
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
  NSInteger row = [table selectedRow];

  if (row < 0 || row >= (NSInteger)[shown count])
    {
      return;
    }
  NSDictionary *item = [shown objectAtIndex: row];
  [self awaitVolume];
  NSString *error = [media insert: item];

  [status setStringValue: error ?: [NSString stringWithFormat:
    @"Inserted %@.", [item objectForKey: @"title"]]];
}

- (void) fetched: (NSString *)error
{
  [status setStringValue: error ?: @"Inserted Infinite HD."];
  if (error == nil)
    {
      [self awaitVolume];
    }
}

- (void) hd: (id)sender
{
  BOOL on = [hd state] == NSOnState;

  [[NSUserDefaults standardUserDefaults] setBool: on
                                          forKey: BlueInfiniteHDDefault];
  if (!on)
    {
      [status setStringValue: @"Infinite HD stays until the next start."];
      return;
    }
  [status setStringValue: @"Fetching Infinite HD..."];
  __weak BlueLibrary *weakSelf = self;
  [media insertInfiniteHD: ^(NSString *error) {
      [weakSelf fetched: error];
    }];
}
@end
