/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Stands in the Dock for one program running in the guest.  Blue makes a
 * bundle for it around a copy of this tool (BlueStandIns.m), with that
 * program's name, icon and place in the guest.  Blue runs it with pipes;
 * kept in the Dock and started from there, it reaches Blue over a socket,
 * starting Blue if need be, and asks for its program.  Either way "quit" is
 * written to Blue when the Dock asks for that, "open", a tab and a path for
 * each file dropped on the icon, and the end of the input says
 * that the program or Blue is gone.  It has no windows.
 */

#import <AppKit/AppKit.h>

#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

static BOOL over;
static NSFileHandle *input, *output;
/* Files dropped before Blue was reached. */
static NSMutableArray *dropped;

static void Tell(NSString *what)
{
  NSData *line = [[what stringByAppendingString: @"\n"]
                   dataUsingEncoding: NSUTF8StringEncoding];

  @try
    {
      [output writeData: line];
    }
  @catch (NSException *e)
    {
      /* Blue has gone; the end of the input follows. */
    }
}

/* Where the program belongs: the keys of BlueEnvironment.h. */
static NSString *Info(NSString *key)
{
  return [[NSBundle mainBundle] objectForInfoDictionaryKey: key] ?: @"";
}

/* Bundles from before this was recorded are SheepRazor's. */
static NSString *Backend(void)
{
  NSString *backend = Info(@"BlueBackend");

  return [backend length] ? backend : @"SheepRazor";
}

/* A connection to the Blue that runs that backend, or -1. */
static int Connect(void)
{
  struct sockaddr_un address = { .sun_family = AF_UNIX };
  const char *path = [[[[NSSearchPathForDirectoriesInDomains(
      NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject]
    stringByAppendingPathComponent: @"Blue"]
    stringByAppendingPathComponent:
      [NSString stringWithFormat: @"StandIns-%@.sock", Backend()]]
    fileSystemRepresentation];
  int fd;

  if (strlen(path) >= sizeof(address.sun_path))
    {
      return -1;
    }
  strcpy(address.sun_path, path);
  fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd >= 0 && connect(fd, (struct sockaddr *)&address, sizeof(address)) != 0)
    {
      close(fd);
      fd = -1;
    }
  return fd;
}

static void StartBlue(void)
{
  NSString *blue = [[NSBundle mainBundle]
                     objectForInfoDictionaryKey: @"BlueApplication"];

  if (![[NSFileManager defaultManager] fileExistsAtPath: blue])
    {
      blue = @"Blue";
    }
  NSString *system = Info(@"BlueSystem");
  NSString *program = [blue stringByAppendingPathComponent: @"Blue"];

  if (![[NSFileManager defaultManager] isExecutableFileAtPath: program])
    {
      [[NSWorkspace sharedWorkspace] launchApplication: blue];
      return;
    }
  /* Blue starts that environment beside any other; one already running it
     comes forward instead. */
  NSMutableArray *arguments = [NSMutableArray arrayWithObjects:
    @"-BlueBackend", Backend(), nil];

  if ([system length] > 0)
    {
      [arguments addObject: [@"-BlueSystem-" stringByAppendingString: Backend()]];
      [arguments addObject: system];
    }
  [NSTask launchedTaskWithLaunchPath: program arguments: arguments];
}

@interface StandIn : NSObject <NSApplicationDelegate>
@end

@implementation StandIn
- (void) listen
{
  [[NSNotificationCenter defaultCenter] addObserver: self
    selector: @selector(heard:)
        name: NSFileHandleReadCompletionNotification object: input];
  [input readInBackgroundAndNotify];
}

/* Blue takes connections once the guest has started, which takes a while
   when Blue had to be started first. */
- (void) reach: (NSTimer *)timer
{
  static int tries;
  int fd = Connect();

  if (fd < 0)
    {
      if (tries == 0)
        {
          StartBlue();
        }
      if (++tries > 600)
        {
          over = YES;
          [NSApp terminate: nil];
        }
      return;
    }
  [timer invalidate];
  input = output = [[NSFileHandle alloc] initWithFileDescriptor: fd
                                         closeOnDealloc: YES];
  Tell([NSString stringWithFormat: @"%d\n%@\n%@\n%@", getpid(),
         Info(@"BlueGuestPath"), Info(@"BlueBackend"), Info(@"BlueSystem")]);
  for (NSString *path in dropped)
    {
      Tell([@"open\t" stringByAppendingString: path]);
    }
  dropped = nil;
  [self listen];
}

- (BOOL) application: (NSApplication *)app openFile: (NSString *)path
{
  if (output != nil)
    {
      Tell([@"open\t" stringByAppendingString: path]);
    }
  else
    {
      if (dropped == nil)
        {
          dropped = [[NSMutableArray alloc] init];
        }
      [dropped addObject: path];
    }
  return YES;
}

- (void) applicationDidFinishLaunching: (NSNotification *)note
{
  if (input != nil)
    {
      [self listen];
      return;
    }
  [NSTimer scheduledTimerWithTimeInterval: 0.5 target: self
    selector: @selector(reach:) userInfo: nil repeats: YES];
}

- (void) heard: (NSNotification *)note
{
  if ([[[note userInfo] objectForKey: NSFileHandleNotificationDataItem]
        length] == 0)
    {
      over = YES;
      [NSApp terminate: nil];
      return;
    }
  [[note object] readInBackgroundAndNotify];
}

- (NSApplicationTerminateReply) applicationShouldTerminate: (NSApplication *)app
{
  if (!over && output != nil)
    {
      Tell(@"quit");
    }
  return NSTerminateNow;
}
@end

int main(int argc, const char **argv)
{
  @autoreleasepool
    {
      if (getenv("BLUE_STAND_IN") != NULL)
        {
          input = [NSFileHandle fileHandleWithStandardInput];
          output = [NSFileHandle fileHandleWithStandardOutput];
        }
      /* A bundle that does not say which program it stands for: Blue is
         what to start. */
      else if ([[NSBundle mainBundle]
                 objectForInfoDictionaryKey: @"BlueGuestPath"] == nil)
        {
          StartBlue();
          return 0;
        }
      NSApplication *app = [NSApplication sharedApplication];
      StandIn *delegate = [[StandIn alloc] init];
      NSMenu *menu = [[NSMenu alloc] init];

      [menu addItemWithTitle: @"Quit" action: @selector(terminate:)
               keyEquivalent: @"q"];
      [app setMainMenu: menu];
      [app setDelegate: delegate];
      [app run];
    }
  return 0;
}
