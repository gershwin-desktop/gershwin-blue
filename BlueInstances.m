/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueInstances.h"
#import "BlueBackends.h"
#import "BlueEnvironment.h"

#include <fcntl.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

/* Each backend's folder holds "running" (locked while a Blue has it, with the
   name of the system it runs) and "running.sock". */
static NSString *Path(NSString *backend, NSString *file)
{
  NSString *folder = [[[NSSearchPathForDirectoriesInDomains(
      NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject]
    stringByAppendingPathComponent: @"Blue"]
    stringByAppendingPathComponent: backend];

  [[NSFileManager defaultManager] createDirectoryAtPath: folder
    withIntermediateDirectories: YES attributes: nil error: NULL];
  return [folder stringByAppendingPathComponent: file];
}

/* The lock is free: taken, with its descriptor, or -1. */
static int Lock(NSString *backend)
{
  int fd = open([Path(backend, @"running") fileSystemRepresentation],
                O_RDWR | O_CREAT | O_CLOEXEC, 0600);

  if (fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) != 0)
    {
      close(fd);
      fd = -1;
    }
  return fd;
}

static NSString *ownBackend;

NSString *BlueInstanceBackend(void)
{
  return ownBackend;
}

BOOL BlueInstanceClaim(NSString *backend)
{
  int fd = -1;

  /* Another may be holding it for an instant, to see whether it is free. */
  for (int i = 0; i < 5 && fd < 0; i++)
    {
      if (i > 0)
        {
          usleep(20000);
        }
      fd = Lock(backend);
    }
  if (fd < 0)
    {
      return NO;
    }
  ftruncate(fd, 0);
  ownBackend = backend;

  /* Gershwin has one copy of an application run: it would have the second
     environment leave again.  The lock above is what keeps each to one. */
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSMutableDictionary *arguments
    = [[defaults volatileDomainForName: NSArgumentDomain] mutableCopy];

  [arguments setObject: @"NO" forKey: @"NSUseRunningCopy"];
  [defaults removeVolatileDomainForName: NSArgumentDomain];
  [defaults setVolatileDomain: arguments forName: NSArgumentDomain];
  return YES;
}

void BlueInstanceRunsSystem(NSString *backend, NSString *system)
{
  [(system ?: @"") writeToFile: Path(backend, @"running") atomically: NO
                      encoding: NSUTF8StringEncoding error: NULL];
}

/* nil when no Blue runs "backend"; else its system, which may be empty. */
static NSString *Running(NSString *backend)
{
  if (![backend isEqualToString: ownBackend])
    {
      int fd = Lock(backend);

      if (fd >= 0)
        {
          close(fd);
          return nil;
        }
    }
  return [NSString stringWithContentsOfFile: Path(backend, @"running")
                                   encoding: NSUTF8StringEncoding
                                      error: NULL] ?: @"";
}

static BOOL Address(NSString *backend, struct sockaddr_un *address)
{
  const char *path = [Path(backend, @"running.sock") fileSystemRepresentation];

  memset(address, 0, sizeof(*address));
  address->sun_family = AF_UNIX;
  if (strlen(path) >= sizeof(address->sun_path))
    {
      return NO;
    }
  strcpy(address->sun_path, path);
  return YES;
}

BOOL BlueInstanceHandOver(NSString *backend, NSString *path)
{
  struct sockaddr_un address;
  const char *text = path ? [path fileSystemRepresentation] : "";
  BOOL sent = NO;

  if (!Address(backend, &address))
    {
      return NO;
    }
  /* One that has only just started may not be listening yet. */
  for (int i = 0; i < 50 && !sent; i++)
    {
      int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);

      if (fd >= 0
          && connect(fd, (struct sockaddr *)&address, sizeof(address)) == 0)
        {
          sent = write(fd, text, strlen(text)) == (ssize_t)strlen(text);
        }
      else
        {
          usleep(100000);
        }
      close(fd);
    }
  return sent;
}

@interface BlueInstances : NSObject
{
@public
  int listening;
  void (^handler)(NSString *path);
}
@end

@implementation BlueInstances

- (void) tick: (NSTimer *)timer
{
  int fd = accept(listening, NULL, NULL);

  if (fd < 0)
    {
      return;
    }
  NSMutableData *data = [NSMutableData data];
  char part[1024];
  ssize_t n;

  /* The other end writes at once and closes. */
  fcntl(fd, F_SETFL, 0);
  while ((n = read(fd, part, sizeof(part))) > 0 && [data length] < 16384)
    {
      [data appendBytes: part length: n];
    }
  close(fd);
  handler([data length] == 0 ? nil
            : [[NSFileManager defaultManager]
                stringWithFileSystemRepresentation: [data bytes]
                                            length: [data length]]);
}

/* A menu item's action. */
- (void) show: (NSMenuItem *)sender
{
  NSDictionary *chosen = [sender representedObject];
  NSString *backend = [chosen objectForKey: @"backend"];

  if (Running(backend) != nil)
    {
      BlueInstanceHandOver(backend, nil);
      return;
    }
  NSDictionary *wanted = @{ BlueEnvironmentBackend: backend,
    BlueEnvironmentSystem: [chosen objectForKey: @"system"] ?: @"" };

  NSTask *task = [[NSTask alloc] init];
  NSMutableDictionary *environment
    = [[[NSProcessInfo processInfo] environment] mutableCopy];

  /* It starts its environment even if Shift is held. */
  [environment setObject: @"1" forKey: @"BLUE_START_NOW"];
  [task setEnvironment: environment];
  [task setLaunchPath: [[NSBundle mainBundle] executablePath]];
  [task setArguments: BlueEnvironmentArguments(wanted)];
  [task launch];
}

@end

static BlueInstances *environments;

static BlueInstances *Shared(void)
{
  if (environments == nil)
    {
      environments = [[BlueInstances alloc] init];
    }
  return environments;
}

void BlueInstanceListen(NSString *backend, void (^handler)(NSString *path))
{
  struct sockaddr_un address;
  int fd;

  if (!Address(backend, &address))
    {
      return;
    }
  unlink(address.sun_path);
  fd = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
  if (fd < 0 || bind(fd, (struct sockaddr *)&address, sizeof(address)) != 0
      || listen(fd, 8) != 0)
    {
      NSLog(@"Blue: other environments cannot reach this one");
      close(fd);
      return;
    }
  Shared()->listening = fd;
  Shared()->handler = [handler copy];
  [NSTimer scheduledTimerWithTimeInterval: 0.2 target: Shared()
    selector: @selector(tick:) userInfo: nil repeats: YES];
}

static BOOL Several(NSArray *systems)
{
  return [[NSSet setWithArray: [systems valueForKey: @"backend"]] count] > 1;
}

NSString *BlueInstancesState(void)
{
  NSArray *systems = BlueStartupSystems();
  NSMutableString *state = [NSMutableString string];

  if (Several(systems))
    {
      for (NSDictionary *s in systems)
        {
          NSString *running = Running([s objectForKey: @"backend"]);

          [state appendFormat: @"%@;", running ?: @"-"];
        }
    }
  return state;
}

void BlueInstancesAddMenu(NSMenu *menu)
{
  NSArray *systems = BlueStartupSystems();

  if (!Several(systems))
    {
      return;
    }
  NSMenu *sub = [[NSMenu alloc] initWithTitle: @"Environments"];

  [sub setAutoenablesItems: NO];
  for (NSDictionary *s in systems)
    {
      NSString *running = Running([s objectForKey: @"backend"]);
      NSString *system = [s objectForKey: @"system"];
      BOOL this = running != nil
        && (system == nil || [running isEqualToString: system]);
      NSString *title = [s objectForKey: @"title"];
      NSString *runsOn = [s objectForKey: @"runsOn"];

      /* Where two emulators start the same system, say which is which. */
      if (runsOn != nil && [[[systems valueForKey: @"title"]
            indexesOfObjectsPassingTest: ^BOOL (id t, NSUInteger i, BOOL *stop) {
              return [t isEqual: [s objectForKey: @"title"]];
            }] count] > 1)
        {
          title = [NSString stringWithFormat: @"%@ (%@)", title, runsOn];
        }
      NSMenuItem *item = (NSMenuItem *)[sub
        addItemWithTitle: title
                  action: @selector(show:) keyEquivalent: @""];

      [item setTarget: Shared()];
      [item setRepresentedObject: s];
      [item setState: this ? NSOnState : NSOffState];
      /* An emulator runs one of its systems at a time. */
      [item setEnabled: running == nil || this];
    }
  [menu setSubmenu: sub
           forItem: [menu addItemWithTitle: @"Environments" action: NULL
                             keyEquivalent: @""]];
}
