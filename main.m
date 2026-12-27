/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

#import "BlueDownload.h"
#import "BlueClipboard.h"
#import "BlueLinks.h"
#import "BlueBackends.h"
#import "BlueDiskImages.h"
#import "BlueInstances.h"
#import "BlueFiles.h"
#import "BlueGuest.h"
#import "BlueIdle.h"
#import "BlueLog.h"
#import "BlueQuit.h"
#import "BlueWatchdog.h"
#import "BlueLibrary.h"
#import "BlueMedia.h"
#import "BlueNativeMenuBar.h"
#import "BluePrint.h"
#import "BlueOverlayMenuBar.h"
#import "BluePreferences.h"
#import "BlueRecovery.h"
#import "BlueScreenView.h"
#import "BlueSetup.h"
#import "BlueStartup.h"
#import "BlueWindows.h"
#import "BlueViews.h"
#import "BlueStandIns.h"
#import "BlueEnvironment.h"

#include <X11/Xlib.h>
#include <signal.h>
#include <stdlib.h>
#include <unistd.h>

/* Written only when a menu bar is chosen by hand.  "BlueMenuBar", which
   earlier builds wrote at every start, is not read. */
static NSString * const BlueMenuBarDefault = @"BlueMenuStyle";
static NSString * const BlueBootTimeDefault = @"BlueBootSeconds";
/* Set when Blue starts itself again to start the environment. */
static NSString * const BlueStartNow = @"BLUE_START_NOW";

/* Set by SIGTERM, as at logout; watchTick: then quits as from the menu. */
static volatile sig_atomic_t told;

static void Told(int signal)
{
  told = 1;
}

static BOOL ShiftHeld(void)
{
  Display *display = XOpenDisplay(NULL);
  Window root, child;
  int rootX, rootY, x, y;
  unsigned mask = 0;

  if (display == NULL)
    {
      return NO;
    }
  XQueryPointer(display, DefaultRootWindow(display), &root, &child,
                &rootX, &rootY, &x, &y, &mask);
  XCloseDisplay(display);
  return (mask & ShiftMask) != 0;
}

@interface BlueController : NSObject <BluePreferencesDelegate>
@end

@implementation BlueController
{
  id<BlueMenuBar> menuBar;
  BluePreferences *preferences;
  NSString *kind;
  BlueDownload *download;
  id<BlueBackend> backend;
  BOOL started;
  BlueStartup *startup;
  NSTimer *bootTimer;
  NSDate *bootStart;
  NSWindow *screenWindow;
  BlueWindows *windows;
  /* The guest's screen shown whole, when such a view is chosen. */
  BlueViews *views;
  NSString *shownView;
  BlueStandIns *standIns;
  BlueIdle *idle;
  BlueWatchdog *watchdog;
  BlueQuit *quitter;
  /* The quit under way is to make a fresh system disk and start again. */
  BOOL resetting;
  BlueMedia *media;
  BlueLibrary *library;
  BOOL ready;
  /* The guest has been asked to shut down, so that Blue can quit; or the user
     has given up on that. */
  BOOL quitting, forced;
  /* Files to open once the guest has started. */
  NSMutableArray *toOpen;
  NSArray *switching;               /* the next Blue's arguments */
  NSDate *switchAsked;
  /* Started with Shift held: Preferences only, until "Start" there. */
  BOOL waiting;
  NSString *loadedSystem;
}

- (void) showMenuBar: (NSString *)newKind
{
  if ([newKind isEqualToString: kind])
    {
      return;
    }
  [menuBar stop];
  kind = newKind;
  if ([kind isEqualToString: BlueMenuBarGershwin])
    {
      menuBar = [[BlueNativeMenuBar alloc] initWithPreferencesTarget: self];
    }
  else
    {
      menuBar = [[BlueOverlayMenuBar alloc] init];
    }
  [menuBar start];
  [preferences showingMenuBar: kind];
}

/* The Mac's own menu bar, laid over the desktop, goes as soon as the guest
   is told to shut down, before its screen turns black. */
- (void) hideMenuBar: (BOOL)hide
{
  if ([menuBar respondsToSelector: @selector(setHidden:)])
    {
      [menuBar setHidden: hide];
    }
}

/* The bar the last choice made by hand asks for. */
- (NSString *) chosenMenuBar
{
  return [[[NSUserDefaults standardUserDefaults]
            stringForKey: BlueMenuBarDefault] isEqualToString: BlueMenuBarMacOS]
    ? BlueMenuBarMacOS : BlueMenuBarGershwin;
}

/* A choice made by hand, which the next start keeps. */
- (void) useMenuBar: (NSString *)newKind
{
  [[NSUserDefaults standardUserDefaults] setObject: newKind
                                            forKey: BlueMenuBarDefault];
  [[NSUserDefaults standardUserDefaults] synchronize];
  /* The guest's screen shown whole has its menu bar in it. */
  if (!waiting && views == nil)
    {
      [self showMenuBar: newKind];
    }
}

- (void) useGershwinMenuBar: (id)sender
{
  [self useMenuBar: BlueMenuBarGershwin];
}

- (void) useBlueMenuBar: (id)sender
{
  [self useMenuBar: BlueMenuBarMacOS];
}

- (id<BlueBackend>) backend
{
  return backend;
}

- (BOOL) wholeScreen
{
  return [backend respondsToSelector: @selector(showsWholeScreen)]
    && [backend showsWholeScreen];
}

- (BOOL) viewModes
{
  return [[NSUserDefaults standardUserDefaults]
           boolForKey: BlueViewModesDefault];
}

/* Only the guests' own menu bar and ours can go away and come back. */
- (BOOL) ownMenusOnly
{
  return [backend respondsToSelector: @selector(ownMenusOnly)]
    && [backend ownMenusOnly];
}

- (NSString *) view
{
  if (shownView != nil)
    {
      return shownView;
    }
  return [self wholeScreen] ? BlueViewWindow : BlueViewSeparate;
}

- (void) refreshViewMenu
{
  if ([self wholeScreen] || [self ownMenusOnly])
    {
      [self ownMenu];
    }
  else if ([menuBar respondsToSelector: @selector(refresh)])
    {
      [(BlueNativeMenuBar *)menuBar refresh];
    }
}

/* Shows the guest this way; -useView: also keeps the choice. */
- (void) showView: (NSString *)wanted
{
  BOOL whole = [self wholeScreen];
  BOOL separate = !whole && [wanted isEqualToString: BlueViewSeparate];

  if (!ready)
    {
      return;
    }
  shownView = separate ? BlueViewSeparate
    : [wanted isEqualToString: BlueViewFullScreen] ? BlueViewFullScreen
    : BlueViewWindow;
  if (separate || (whole && ![self viewModes]))
    {
      if (views != nil)
        {
          [views close];
          views = nil;
          windows.hidden = NO;
          if (whole)
            {
              [self showScreen];
            }
          else if (![self ownMenusOnly])
            {
              [self showMenuBar: [self chosenMenuBar]];
            }
        }
    }
  else
    {
      [screenWindow close];
      screenWindow = nil;
      if (views == nil)
        {
          __weak BlueController *weakSelf = self;
          views = [[BlueViews alloc] initWithSeparateWindows: !whole
            leave: ^(NSString *to) {
              [weakSelf useView: to];
            }];
          windows.hidden = YES;
          if (!whole && ![self ownMenusOnly])
            {
              [self showMenuBar: BlueMenuBarGershwin];
            }
        }
      [views show: [shownView isEqualToString: BlueViewFullScreen]];
    }
  [self refreshViewMenu];
  [preferences showingView: shownView];
}

- (void) useView: (NSString *)wanted
{
  [[NSUserDefaults standardUserDefaults] setObject: wanted
                                            forKey: BlueViewDefault];
  [[NSUserDefaults standardUserDefaults] synchronize];
  [self showView: wanted];
}

- (void) viewModesChanged
{
  if (!ready)
    {
      return;
    }
  [self showView: [self viewModes]
    ? ([self wholeScreen] ? BlueViewWindow : [self view]) : BlueViewSeparate];
  [preferences showingView: [self view]];
}

- (void) chooseView: (NSMenuItem *)sender
{
  [self useView: [sender representedObject]];
}

/* The View submenu of Blue's menu, when the setting offers it. */
- (void) addViewMenuTo: (NSMenu *)blue
{
  if (![self viewModes] || !ready)
    {
      return;
    }
  NSMenu *menu = [[NSMenu alloc] initWithTitle: @"View"];
  NSArray *offered = @[ @[ BlueViewSeparate, @"Separate Windows" ],
                        @[ BlueViewWindow, @"In a Window" ],
                        @[ BlueViewFullScreen, @"Full Screen" ] ];

  [menu setAutoenablesItems: NO];
  for (NSArray *one in offered)
    {
      NSString *kindOfView = [one objectAtIndex: 0];

      if ([self wholeScreen] && [kindOfView isEqualToString: BlueViewSeparate])
        {
          continue;
        }
      NSMenuItem *item = (NSMenuItem *)[menu
        addItemWithTitle: [one objectAtIndex: 1]
                  action: @selector(chooseView:) keyEquivalent: @""];

      [item setTarget: self];
      [item setRepresentedObject: kindOfView];
      [item setState: [[self view] isEqualToString: kindOfView]
                        ? NSOnState : NSOffState];
    }
  [blue setSubmenu: menu
           forItem: [blue addItemWithTitle: @"View" action: NULL
                             keyEquivalent: @""]];
}

- (BOOL) hasDrives
{
  return [backend respondsToSelector: @selector(hasDrives)]
    && [backend hasDrives];
}

/* The menu where there are no menus of the guest's to show. */
- (void) ownMenu
{
  NSMenu *main = [[NSMenu alloc] initWithTitle: @"Blue"];
  NSMenu *blue = [[NSMenu alloc] initWithTitle: @"Blue"];

  [blue addItemWithTitle: @"Preferences..."
                  action: @selector(showPreferences:) keyEquivalent: @","];
  [blue addItem: (id<NSMenuItem>)[NSMenuItem separatorItem]];
  if (!waiting && [self hasDrives])
    {
      [blue addItemWithTitle: @"Disks and CDs..."
                      action: @selector(showLibrary:) keyEquivalent: @""];
    }
  BlueDiskImagesMenu(blue);
  if (![[blue itemArray].lastObject isSeparatorItem])
    {
      [blue addItem: (id<NSMenuItem>)[NSMenuItem separatorItem]];
    }
  BlueInstancesAddMenu(blue);
  [self addViewMenuTo: blue];
  if (![[blue itemArray].lastObject isSeparatorItem])
    {
      [blue addItem: (id<NSMenuItem>)[NSMenuItem separatorItem]];
    }
  [blue addItemWithTitle: @"Quit" action: @selector(terminate:)
           keyEquivalent: @"q"];
  [main setSubmenu: blue
           forItem: [main addItemWithTitle: @"Blue" action: NULL
                             keyEquivalent: @""]];
  [NSApp setMainMenu: main];
}

/* The action of Blue's "Preferences..." menu item, and of a secondary click
   on the Mac OS menu bar, where there is no Blue menu. */
- (void) showPreferences: (id)sender
{
  if (ready)
    {
      [preferences show: kind];
    }
  else if (waiting)
    {
      NSString *stored = [[NSUserDefaults standardUserDefaults]
                           stringForKey: BlueMenuBarDefault];

      [preferences show: [stored isEqualToString: BlueMenuBarMacOS]
                           ? BlueMenuBarMacOS : BlueMenuBarGershwin];
    }
}

- (BOOL) waiting
{
  return waiting;
}

- (void) showLibrary: (id)sender
{
  if (!ready || ![self hasDrives])
    {
      return;
    }
  if (library == nil)
    {
      library = [[BlueLibrary alloc] initWithMedia: media];
    }
  [library show];
}

- (void) showScreen
{
  if (views != nil)
    {
      [views show: [shownView isEqualToString: BlueViewFullScreen]];
      return;
    }
  if (ready && [self viewModes])
    {
      [self useView: BlueViewWindow];
      return;
    }
  if (screenWindow == nil)
    {
      NSSize host = [[NSScreen mainScreen] frame].size;

      /* The screen's size is in pixels, a window's content in points. */
      CGFloat part = 0.75 / BlueHostScale();
      NSSize size = NSMakeSize(host.width * part, host.height * part);
      int width = 0, height = 0;

      /* A guest shown whole may have a size of its own: show it as it is,
         smaller only when the host's screen cannot hold it. */
      if ([self wholeScreen])
        {
          blueEmu->Lock();
          if (blueEmu->Screen(&width, &height) != NULL && width > 0)
            {
              CGFloat fit = MIN(1.0, MIN(0.9 * host.width / BlueScale() / width,
                                         0.9 * host.height / BlueScale() / height));
              CGFloat points = fit * BlueScale() / BlueHostScale();

              size = NSMakeSize(floor(width * points),
                                floor(height * points));
            }
          blueEmu->Unlock();
        }

      screenWindow = [[NSWindow alloc]
        initWithContentRect: NSMakeRect(0, 0, size.width, size.height)
                  styleMask: NSTitledWindowMask | NSClosableWindowMask
                    backing: NSBackingStoreBuffered
                      defer: NO];
      [screenWindow setTitle: @"Blue Environment"];
      [screenWindow setReleasedWhenClosed: NO];
      BlueScreenView *view = [[BlueScreenView alloc]
        initWithFrame: [[screenWindow contentView] bounds]];
      [screenWindow setContentView: view];
      if ([self wholeScreen])
        {
          /* Its pointer follows the host's without a button down. */
          [screenWindow setAcceptsMouseMovedEvents: YES];
          [screenWindow makeFirstResponder: view];
        }
      [screenWindow center];
      [view start];
    }
  [screenWindow makeKeyAndOrderFront: nil];
}

- (void) fail: (NSString *)why
{
  [startup close];
  NSLog(@"Blue: could not start: %@", why);
  if (NSRunAlertPanel(@"The Blue Environment could not start", @"%@", @"Quit",
                      @"Show Log", nil, why) == NSAlertAlternateReturn)
    {
      BlueLogShow();
    }
  [NSApp terminate: nil];
}

- (void) started
{
  NSString *stored = [[NSUserDefaults standardUserDefaults]
                       stringForKey: BlueMenuBarDefault];

  ready = YES;
  if ([self wholeScreen])
    {
      [self ownMenu];
      [self showScreen];
    }
  else if ([backend respondsToSelector: @selector(ownMenusOnly)]
           && [backend ownMenusOnly])
    {
      [self ownMenu];
    }
  else
    {
      [self showMenuBar: [stored isEqualToString: BlueMenuBarMacOS]
                           ? BlueMenuBarMacOS : BlueMenuBarGershwin];
      standIns = [[BlueStandIns alloc] initWithWindows: windows
        environment: BlueEnvironmentOf(backend)];
      [[NSNotificationCenter defaultCenter] addObserver: self
        selector: @selector(switchAsked:)
            name: BlueStandInsSwitch object: standIns];
      [[NSNotificationCenter defaultCenter] addObserver: self
        selector: @selector(standInUsed:)
            name: BlueStandInsUsed object: standIns];
      [standIns start];
      /* What this Blue was started to open. */
      NSString *program = [[NSUserDefaults standardUserDefaults]
                            stringForKey: @"BlueOpen"];
      if (program != nil)
        {
          [standIns open: program];
        }
    }
  [startup close];
  if ([self viewModes])
    {
      NSString *last = [[NSUserDefaults standardUserDefaults]
                         stringForKey: BlueViewDefault];

      if (last != nil && !([self wholeScreen]
                           && [last isEqualToString: BlueViewSeparate]))
        {
          [self showView: last];
        }
      else
        {
          [self refreshViewMenu];
        }
    }
  for (NSString *path in toOpen)
    {
      BlueFilesOpen(path);
    }
  toOpen = nil;
  BluePrintSetUp([self folder], backend);
  __weak BlueController *weakSelf = self;
  idle = [[BlueIdle alloc] initWithBusyCheck: ^BOOL {
      return [weakSelf busy];
    }];
  watchdog = [[BlueWatchdog alloc] initWithQuietCheck: ^BOOL {
      return [weakSelf silenceExpected];
    } restart: ^{
      [weakSelf forceRestart];
    }];
}

/* The guest is on screen as a whole, or shutting down. */
- (BOOL) busy
{
  NSWindow *shown = [views window] ?: screenWindow;

  return quitting || ([shown isVisible] && ![shown isMiniaturized]);
}

/* The guest takes no events while suspended, or once it is shutting down. */
- (BOOL) silenceExpected
{
  return quitting || [idle paused];
}

/* For a guest that hangs: ends the emulator and starts over. */
- (void) forceRestart
{
  NSLog(@"Blue: forcing a restart of the guest, which does not respond");
  quitting = forced = YES;
  [quitter stop];
  blueEmu->Kill();
  [self startAgain];
}

/* The emulator failed: say so, and offer to start over. */
- (void) recover: (BOOL)whileStarting
{
  [startup close];
  [idle stop];
  [watchdog stop];
  [quitter stop];
  [menuBar stop];
  [standIns stop];
  [views close];
  views = nil;
  [windows stop];
  switch (BlueRecoveryAsk(whileStarting, [[BlueDownload alloc]
            initWithFolder: [self folder] items: [backend downloads]]))
    {
    case BlueRecoveryReset:
      [self resetDisk];
      break;
    case BlueRecoveryRestart:
      [self startAgain];
      break;
    default:
      [NSApp terminate: nil];
    }
}

/*
 * Quits, and starts again with a fresh system disk.  A guest that stays up,
 * because something in it was not to be closed, ends the whole request.
 */
- (void) resetDisk
{
  resetting = YES;
  [self performSelector: @selector(forgetReset) withObject: nil
             afterDelay: 90];
  [NSApp terminate: nil];
}

- (void) forgetReset
{
  resetting = NO;
}

- (instancetype) initWithBackend: (id<BlueBackend>)loaded
{
  if ((self = [super init]))
    {
      backend = loaded;
      loadedSystem = BlueBackendSystem(loaded);
      waiting = getenv([BlueStartNow UTF8String]) == NULL && ShiftHeld();
      unsetenv([BlueStartNow UTF8String]);
    }
  return self;
}

- (BOOL) running
{
  return started && blueEmu->Running();
}

/* A file for the Mac, from the file manager or dropped on Blue's icon.  Until
   the guest has started it cannot take one, so it waits. */
- (BOOL) application: (NSApplication *)app openFile: (NSString *)path
{
  if (!ready)
    {
      if (toOpen == nil)
        {
          toOpen = [NSMutableArray array];
        }
      [toOpen addObject: path];
      return YES;
    }
  [idle wake];
  blueEmu->SetPaused(0);
  return BlueFilesOpen(path);
}

/* Once the guest has shut itself down there is nothing left to show. */
- (void) watchTick: (NSTimer *)tick
{
  if (![self running])
    {
      [tick invalidate];
      if (!quitting && blueEmu->Crashed != NULL && blueEmu->Crashed())
        {
          [self recover: NO];
        }
      else
        {
          [NSApp terminate: nil];
        }
      return;
    }
  if (told)
    {
      told = 0;
      [NSApp terminate: nil];
    }
  BlueClipboardSync();
  BlueLinksSync();
}

/* The startup window closing leaves Blue with its menus only, or with the
   screen window, which GNUstep may not count yet. */
- (BOOL) applicationShouldTerminateAfterLastWindowClosed: (NSApplication *)app
{
  if (waiting)
    {
      return YES;
    }
  return [self wholeScreen] && ![screenWindow isVisible]
    && ![[views window] isVisible];
}

/* Start times differ between emulators and between their systems. */
- (NSString *) bootTimeKey
{
  return [NSString stringWithFormat: @"%@-%@-%@", BlueBootTimeDefault,
                   [backend name], loadedSystem ?: @""];
}

- (void) bootTick: (NSTimer *)tick
{
  NSTimeInterval seconds = -[bootStart timeIntervalSinceNow];
  double usual = [[NSUserDefaults standardUserDefaults]
                   doubleForKey: [self bootTimeKey]];

  if (told)
    {
      /* Still starting: there is nothing unsaved. */
      [NSApp terminate: nil];
      return;
    }
  if (![self running])
    {
      [tick invalidate];
      [self recover: YES];
      return;
    }
  BOOL booted = [backend booted];

  /* A bar that fills only when the last start of this very system says how
     long it takes; once that has passed, it is not known any more. */
  [startup show: @"Starting the Blue Environment..."
       fraction: booted ? 1.0
                 : usual > 0 && seconds < usual * 1.1 ? MIN(seconds / usual, 0.95)
                 : -1];
  if (booted)
    {
      NSLog(@"Blue: desktop after %.1f seconds", seconds);
      [tick invalidate];
      [[NSUserDefaults standardUserDefaults] setDouble: seconds
                                                forKey: [self bootTimeKey]];
      [self started];
      [NSTimer scheduledTimerWithTimeInterval: 0.3 target: self
        selector: @selector(watchTick:) userInfo: nil repeats: YES];
    }
}

/* Each backend keeps its files in a folder of its own. */
- (NSString *) folder
{
  return [[[NSSearchPathForDirectoriesInDomains(
    NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject]
    stringByAppendingPathComponent: @"Blue"]
    stringByAppendingPathComponent: [backend name]];
}

/* As many pixels as fit the host's screen at BlueScale(), but no fewer than
   the Mac can do with. */
- (NSSize) guestScreenSize
{
  NSSize host = [[NSScreen mainScreen] frame].size;

  return NSMakeSize(MAX(floor(host.width / BlueScale()), 640),
                    MAX(floor(host.height / BlueScale()), 480));
}

- (void) boot
{
  NSLog(@"Blue: scale factor %g, Mac screen %@", BlueScale(),
        NSStringFromSize([self guestScreenSize]));

  media = [[BlueMedia alloc] initWithFolder: [self folder]
    readsMFS: [backend respondsToSelector: @selector(readsMFS)]
                && [backend readsMFS]];
  if ([backend respondsToSelector: @selector(infiniteHD)])
    {
      media.infiniteHD = [backend infiniteHD];
    }
  if ([backend respondsToSelector: @selector(driveCount)])
    {
      media.driveCount = [backend driveCount];
    }
  BlueDiskImagesUse([self hasDrives] ? media : nil, [self folder],
    [backend respondsToSelector: @selector(attachesDisksFolder)]
      && [backend attachesDisksFolder]);
  if ([self hasDrives]
      && [[NSUserDefaults standardUserDefaults] boolForKey: BlueInfiniteHDDefault])
    {
      [startup show: @"Fetching Infinite HD..." fraction: 0];
      NSString *missing = [media insertInfiniteHDNow];

      if (missing != nil)
        {
          NSLog(@"Blue: %@", missing);
        }
    }

  BlueFilesAllowRoot([backend respondsToSelector: @selector(sharesRoot)]
                       && [backend sharesRoot]);
  BluePrintStart();
  NSString *error = [backend startInFolder: [self folder]
                                    shared: BlueFilesSharedFolder()
                                    drives: [media drives]
                                    screen: [self guestScreenSize]];

  if (error != nil)
    {
      [self fail: error];
      return;
    }
  started = YES;
  /* A Mac's startup chime comes within the first seconds. */
  if (BlueSuppressesBootChime() && blueEmu->SetMuted != NULL)
    {
      blueEmu->SetMuted(1);
      [self performSelector: @selector(unmute) withObject: nil afterDelay: 5];
    }
  /* Also while starting: the Mac may have something to ask. */
  if (![self wholeScreen])
    {
      windows = [[BlueWindows alloc] init];
      [windows start];
    }
  bootStart = [NSDate date];
  bootTimer = [NSTimer scheduledTimerWithTimeInterval: 0.5 target: self
    selector: @selector(bootTick:) userInfo: nil repeats: YES];
}

- (void) unmute
{
  blueEmu->SetMuted(0);
}

- (void) stopStartup: (id)sender
{
  [download stop];
  [bootTimer invalidate];
  [NSApp terminate: nil];
}

- (void) applicationDidFinishLaunching: (NSNotification *)note
{
  __weak BlueController *weakSelf = self;

  BlueInstanceRunsSystem([backend name], loadedSystem);
  BlueInstanceListen([backend name], ^(NSString *path) {
      [NSApp activateIgnoringOtherApps: YES];
      if (path != nil)
        {
          [weakSelf application: NSApp openFile: path];
        }
    });
  preferences = [[BluePreferences alloc] init];
  [preferences setDelegate: self];
  if (waiting)
    {
      [self ownMenu];
      [self showPreferences: nil];
    }
  else
    {
      [self setUp];
    }
}

- (void) standInUsed: (NSNotification *)note
{
  [idle wake];
  [views bringBack];
}

/*
 * A program kept in the Dock belongs to another system of this backend, which
 * runs one at a time, so it asks to start again with that one.  The guest is shut down
 * as for Quit, so that its programs can ask about unsaved work.
 */
- (void) switchAsked: (NSNotification *)note
{
  NSDictionary *wanted = [[note userInfo] objectForKey: @"environment"];
  NSString *path = [[note userInfo] objectForKey: @"path"];
  NSString *program = [[path componentsSeparatedByString: @":"] lastObject];
  NSString *title = BlueEnvironmentTitle(wanted);

  if (switching != nil && [switchAsked timeIntervalSinceNow] > -60)
    {
      return;
    }
  [NSApp activateIgnoringOtherApps: YES];
  if (![BlueBackendNames() containsObject:
         [wanted objectForKey: BlueEnvironmentBackend]])
    {
      NSRunAlertPanel([NSString stringWithFormat:
          @"\u201c%@\u201d cannot be opened", program], @"%@", @"OK", nil, nil,
        [NSString stringWithFormat: @"It needs %@, which this Blue "
          @"Environment does not include.", title]);
      return;
    }
  if (NSRunAlertPanel(
        [NSString stringWithFormat: @"Restart to open \u201c%@\u201d?", program],
        @"%@", @"Restart", @"Cancel", nil,
        [NSString stringWithFormat: @"It belongs to %@, and %@ is running. "
          @"Programs that are open will quit and can ask you to save first.",
          title, BlueEnvironmentTitle(BlueEnvironmentOf(backend))])
      != NSAlertDefaultReturn)
    {
      return;
    }
  switching = [BlueEnvironmentArguments(wanted)
                arrayByAddingObjectsFromArray: @[ @"-BlueOpen", path ]];
  switchAsked = [NSDate date];
  [NSApp terminate: nil];
}

/*
 * Another Blue takes over once this one has gone: it cannot be run again in
 * this process, which the system already knows under Blue's name.
 */
- (void) launchAnother
{
  NSTask *task = [[NSTask alloc] init];
  NSMutableDictionary *environment
    = [[[NSProcessInfo processInfo] environment] mutableCopy];
  NSArray *arguments = [[NSProcessInfo processInfo] arguments];

  if (switching != nil)
    {
      arguments = [BlueEnvironmentStripped(arguments)
                    arrayByAddingObjectsFromArray: switching];
    }
  else if ([arguments containsObject: @"-BlueOpen"])
    {
      /* The same environment again, without opening that once more. */
      NSMutableArray *kept = [arguments mutableCopy];
      NSUInteger at = [kept indexOfObject: @"-BlueOpen"];

      [kept removeObjectsInRange:
              NSMakeRange(at, MIN(2, [kept count] - at))];
      arguments = kept;
    }

  [environment setObject: @"1" forKey: BlueStartNow];
  [task setEnvironment: environment];
  [task setLaunchPath: @"/bin/sh"];
  [task setArguments: [@[ @"-c",
      @"while kill -0 \"$0\" 2>/dev/null; do sleep 0.2; done; exec \"$@\"",
      [NSString stringWithFormat: @"%d", getpid()],
      [[NSBundle mainBundle] executablePath] ]
    arrayByAddingObjectsFromArray:
      [arguments subarrayWithRange: NSMakeRange(1, [arguments count] - 1)]]];
  [[NSUserDefaults standardUserDefaults] synchronize];
  [task launch];
}

- (void) startAgain
{
  /* With what has been chosen, not what this one was started with. */
  switching = @[];
  [self launchAnother];
  switching = nil;
  [NSApp terminate: nil];
}

/* "Start" in Preferences. */
- (void) start
{
  NSString *chosen = [[NSUserDefaults standardUserDefaults]
                       stringForKey: BlueBackendDefault];
  NSString *system = BlueBackendSystem(backend);

  /* One backend can be loaded in a run, and it is told its system then:
     for another of either, Blue starts again. */
  if (([BlueBackendNames() containsObject: chosen]
       && ![chosen isEqualToString: [backend name]])
      || (system != loadedSystem && ![system isEqualToString: loadedSystem]))
    {
      [self startAgain];
      return;
    }
  waiting = NO;
  [preferences close];
  [self setUp];
}

/* Downloads what is missing, then starts the environment. */
- (void) setUp
{
  download = [[BlueDownload alloc] initWithFolder: [self folder]
                                            items: [backend downloads]];
  startup = [[BlueStartup alloc] initWithTarget: self
                                           stop: @selector(stopStartup:)];
  __weak BlueController *weakSelf = self;
  BlueSetUp(download, startup, [backend downloadQuestion], ^{
      [weakSelf boot];
    });
}

/*
 * A running guest is asked to shut down, and Blue stays as it is meanwhile:
 * its programs may have things to ask about unsaved work.  Once the guest has
 * gone, watchTick: quits for good.
 */
- (NSApplicationTerminateReply) applicationShouldTerminate: (NSApplication *)app
{
  if (!ready || ![self running]
      || ![backend respondsToSelector: @selector(askToShutDown)])
    {
      return NSTerminateNow;
    }
  if (quitting)
    {
      /* The Mac may have something to answer, maybe from its menus. */
      [self hideMenuBar: NO];
      NSInteger answer = NSRunAlertPanel(
        @"The Blue Environment has not shut down yet", @"%@",
        @"Keep Waiting", @"Quit Anyway", @"Ask Again",
        @"A program in it may be waiting for an answer. Quitting now "
        @"loses work that is not saved.");

      if (answer == NSAlertAlternateReturn)
        {
          forced = YES;
          [quitter stop];
          return NSTerminateNow;
        }
      if (answer == NSAlertDefaultReturn || ![self running])
        {
          return [self running] ? NSTerminateCancel : NSTerminateNow;
        }
    }
  quitting = YES;
  [idle wake];
  if (quitter == nil)
    {
      quitter = [[BlueQuit alloc] initWithWindows: windows];
    }
  id<BlueBackend> guest = backend;
  __weak BlueController *weakSelf = self;
  [quitter start: ^{
      [weakSelf hideMenuBar: YES];
      [guest askToShutDown];
    }];
  return NSTerminateCancel;
}

- (void) applicationWillTerminate: (NSNotification *)note
{
  NSLog(@"Blue: quitting");
  if (resetting)
    {
      BlueRecoveryWantReset();
      [self launchAnother];
    }
  /* Not long after it was asked for: a quit that was given up on, because a
     program had unsaved work, must not switch a later one. */
  else if (switching != nil && [switchAsked timeIntervalSinceNow] > -300)
    {
      [self launchAnother];
    }
  /* Else the guest is heard beeping as it is asked to shut down.  Nothing
     can stop Blue from quitting any more at this point. */
  if (blueEmu->SetMuted != NULL)
    {
      [NSObject cancelPreviousPerformRequestsWithTarget: self
        selector: @selector(unmute) object: nil];
      blueEmu->SetMuted(1);
    }
  [download stop];
  [menuBar stop];
  [standIns stop];
  [windows stop];
  if (started && !forced)
    {
      [backend shutDown];
    }
  if ([self running])
    {
      /* Its thread must not see the program being taken apart. */
      [[NSUserDefaults standardUserDefaults] synchronize];
      _exit(0);
    }
}
@end

int main(int argc, const char **argv)
{
  @autoreleasepool
    {
      /* A stopped emulator must not take Blue with it. */
      signal(SIGPIPE, SIG_IGN);
      signal(SIGTERM, Told);
      signal(SIGHUP, Told);
      [NSApplication sharedApplication];
      /* Before anything can ask for the emulator. */
      id<BlueBackend> backend = BlueBackendLoad();

      if (backend == nil)
        {
          NSLog(@"Blue: no backend is built into this Blue.app");
          return 1;
        }
      /* The environment asked for may be running: hand over to it. */
      if (!BlueInstanceClaim([backend name]))
        {
          return BlueInstanceHandOver([backend name],
                   [[NSUserDefaults standardUserDefaults]
                     stringForKey: @"GSFilePath"]) ? 0 : 1;
        }
      BlueLogStart([[[NSSearchPathForDirectoriesInDomains(
          NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject]
        stringByAppendingPathComponent: @"Blue"]
        stringByAppendingPathComponent: [backend name]]);
      BlueController *controller = [[BlueController alloc] initWithBackend: backend];
      [NSApp setDelegate: (id)controller];
      [NSApp run];
    }
  return 0;
}
