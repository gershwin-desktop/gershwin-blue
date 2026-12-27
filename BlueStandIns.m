/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The Dock shows applications, so each program running in the guest gets one
 * to stand for it: a bundle with its name and icon around the BlueStandIn
 * tool (StandIn/main.m), running for as long as the program does.  The
 * bundle stays, with the program's place in the guest, so that the Dock can
 * keep it: started from there, the tool asks Blue for the program over a
 * socket and stands for it in the same way.
 */

#import "BlueStandIns.h"
#import "BlueBackends.h"
#import "BlueEnvironment.h"
#import "BlueFiles.h"
#import "BlueGuest.h"
#import "BlueGuestMenus.h"
#import "BlueIdentity.h"
#import "BlueWindows.h"

#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

/* One program's stand-in. */
@interface BlueStandInTask : NSObject
@property uint64_t program;          /* 0 while it is being opened */
@property (copy) NSString *name;     /* as the guest calls it */
@property (copy) NSString *path;     /* where it is in the guest */
@property (strong) NSTask *task;     /* nil when the Dock started it */
@property (strong) NSFileHandle *input, *output;
@property pid_t pid;
@property NSTimeInterval ended;      /* 0 while it runs */
@property NSTimeInterval asked;      /* when its program was asked for */
@property (strong) NSMutableData *heard;    /* not yet a whole line */
@property (strong) NSMutableArray *files;   /* waiting for the program */
@end

@implementation BlueStandInTask
@end

NSString * const BlueStandInsSwitch = @"BlueStandInsSwitch";
NSString * const BlueStandInsUsed = @"BlueStandInsUsed";

/* How long a program the Dock asked for may take to show up. */
static const NSTimeInterval Opening = 90;

@implementation BlueStandIns
{
  BlueWindows *windows;
  NSMutableDictionary *standIns;     /* by program number */
  NSMutableArray *opening;           /* started by the Dock */
  NSMutableArray *calling;           /* connected, not yet said for what */
  NSTimer *timer;
  NSString *folder, *socketPath;
  NSDictionary *environment;         /* the one running */
  NSString *asked;                   /* a program to bring forward when seen */
  int listening;
  Display *dpy;
}

- (instancetype) initWithWindows: (BlueWindows *)shown
                     environment: (NSDictionary *)running
{
  if ((self = [super init]))
    {
      NSString *support = [[NSSearchPathForDirectoriesInDomains(
                              NSApplicationSupportDirectory, NSUserDomainMask,
                              YES) firstObject]
                            stringByAppendingPathComponent: @"Blue"];

      windows = shown;
      environment = [running copy];
      standIns = [[NSMutableDictionary alloc] init];
      opening = [[NSMutableArray alloc] init];
      calling = [[NSMutableArray alloc] init];
      folder = [support stringByAppendingPathComponent: @"StandIns"];
      /* One for each backend, as each may have a Blue running. */
      socketPath = [support stringByAppendingPathComponent:
        [NSString stringWithFormat: @"StandIns-%@.sock",
          [running objectForKey: BlueEnvironmentBackend]]];
      listening = -1;
    }
  return self;
}

/* Where stand-ins the Dock starts ask for their program. */
- (void) listen
{
  struct sockaddr_un address = { .sun_family = AF_UNIX };
  const char *path = [socketPath fileSystemRepresentation];

  [[NSFileManager defaultManager] createDirectoryAtPath: folder
    withIntermediateDirectories: YES attributes: nil error: NULL];
  if (strlen(path) >= sizeof(address.sun_path))
    {
      return;
    }
  strcpy(address.sun_path, path);
  unlink(path);
  listening = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
  if (listening >= 0
      && (bind(listening, (struct sockaddr *)&address, sizeof(address)) != 0
          || listen(listening, 8) != 0))
    {
      close(listening);
      listening = -1;
    }
}

- (void) open: (NSString *)path
{
  NSData *mac = [path dataUsingEncoding: NSMacOSRomanStringEncoding
                   allowLossyConversion: NO];

  if ([mac length] > 0 && [mac length] <= 255)
    {
      NSMutableData *name = [mac mutableCopy];

      [name appendBytes: "" length: 1];
      blueEmu->Open([name bytes]);
      asked = [path copy];
    }
}

- (void) start
{
  [self listen];
  if (blueEmu->Apps != NULL)
    {
      dpy = XOpenDisplay(NULL);
      if (dpy != NULL)
        {
          XSelectInput(dpy, DefaultRootWindow(dpy), PropertyChangeMask);
        }
    }
  timer = [NSTimer scheduledTimerWithTimeInterval: 0.25 target: self
    selector: @selector(tick:) userInfo: nil repeats: YES];
}

- (void) stop
{
  [timer invalidate];
  for (BlueStandInTask *standIn in [[standIns allValues]
                                     arrayByAddingObjectsFromArray: opening])
    {
      [self end: standIn];
    }
  [standIns removeAllObjects];
  [opening removeAllObjects];
  [calling removeAllObjects];
  if (listening >= 0)
    {
      close(listening);
      unlink([socketPath fileSystemRepresentation]);
      listening = -1;
    }
  if (dpy != NULL)
    {
      XCloseDisplay(dpy);
      dpy = NULL;
    }
}

- (void) front: (BlueStandInTask *)standIn
{
  [[NSNotificationCenter defaultCenter]
    postNotificationName: BlueStandInsUsed object: self];
  blueEmu->FrontApp(standIn.program);
  [windows raiseProgram: standIn.name];
}

/*
 * A click on a Dock icon makes the window manager name that application the
 * frontmost one, in _ACTIVE_APPLICATION on the root window: when it names a
 * stand-in, its program is what has to come forward.
 */
- (void) follow
{
  Atom property = XInternAtom(dpy, "_ACTIVE_APPLICATION", False);
  BOOL changed = NO;

  while (XPending(dpy))
    {
      XEvent event;

      XNextEvent(dpy, &event);
      changed |= event.type == PropertyNotify
        && event.xproperty.atom == property;
    }
  if (!changed)
    {
      return;
    }
  Atom type;
  int format;
  unsigned long n = 0, left;
  unsigned char *value = NULL;

  if (XGetWindowProperty(dpy, DefaultRootWindow(dpy), property, 0, 1, False,
                         XA_CARDINAL, &type, &format, &n, &left, &value)
        == Success && n == 1)
    {
      pid_t pid = *(unsigned long *)value;

      for (BlueStandInTask *standIn in [standIns allValues])
        {
          if (standIn.ended == 0 && standIn.pid == pid)
            {
              [self front: standIn];
            }
        }
    }
  if (value)
    {
      XFree(value);
    }
}

/* Files dropped on the icon, once there is a program to take them. */
- (void) openFiles: (BlueStandInTask *)standIn
{
  if (standIn.program == 0 || [standIn.files count] == 0)
    {
      return;
    }
  NSArray *files = standIn.files;

  standIn.files = nil;
  [self front: standIn];
  for (NSString *path in files)
    {
      BlueFilesOpenWith(path, standIn.program);
    }
}

/* One line from a stand-in. */
- (void) standIn: (BlueStandInTask *)standIn said: (NSString *)line
{
  if ([line isEqualToString: @"quit"])
    {
      if (standIn.program != 0)
        {
          [self front: standIn];
          blueEmu->QuitApp(standIn.program);
        }
    }
  else if ([line hasPrefix: @"open\t"])
    {
      if (standIn.files == nil)
        {
          standIn.files = [NSMutableArray array];
        }
      [standIn.files addObject: [line substringFromIndex: 5]];
      [self openFiles: standIn];
    }
}

/* Takes what a stand-in has written, a line at a time. */
- (void) standIn: (BlueStandInTask *)standIn sent: (NSData *)data
{
  if (standIn.heard == nil)
    {
      standIn.heard = [NSMutableData data];
    }
  [standIn.heard appendData: data];
  while (YES)
    {
      const char *bytes = [standIn.heard bytes];
      const char *end = memchr(bytes, '\n', [standIn.heard length]);

      if (end == NULL)
        {
          return;
        }
      NSString *line = [[NSString alloc] initWithBytes: bytes
        length: end - bytes encoding: NSUTF8StringEncoding];

      [standIn.heard replaceBytesInRange: NSMakeRange(0, end - bytes + 1)
                               withBytes: NULL length: 0];
      if (line != nil)
        {
          [self standIn: standIn said: line];
        }
    }
}

/* The end of its input is what tells it to go. */
- (void) end: (BlueStandInTask *)standIn
{
  [[NSNotificationCenter defaultCenter] removeObserver: self
    name: NSFileHandleReadCompletionNotification object: [standIn output]];
  if (standIn.input == standIn.output)
    {
      shutdown([standIn.input fileDescriptor], SHUT_RDWR);
    }
  [[standIn input] closeFile];
}

- (BOOL) isName: (NSString *)name takenFrom: (NSDictionary *)asking
{
  NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:
    [[[folder stringByAppendingPathComponent:
         [name stringByAppendingPathExtension: @"app"]]
       stringByAppendingPathComponent: @"Resources"]
      stringByAppendingPathComponent: @"Info-gnustep.plist"]];
  NSString *backend = [info objectForKey: BlueEnvironmentBackend];

  return backend != nil
    && !([backend isEqualToString: [asking objectForKey: BlueEnvironmentBackend]]
         && [[info objectForKey: BlueEnvironmentSystem]
              isEqualToString: [asking objectForKey: BlueEnvironmentSystem]]);
}

/* A bundle for the program, and where in it the tool is. */
- (NSString *) bundleFor: (const BlueEmuApp *)app named: (NSString *)name
{
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *bundle = [folder stringByAppendingPathComponent:
    [name stringByAppendingPathExtension: @"app"]];
  NSString *resources = [bundle stringByAppendingPathComponent: @"Resources"];
  NSString *tool = [bundle stringByAppendingPathComponent: name];
  NSString *infoPath = [resources
    stringByAppendingPathComponent: @"Info-gnustep.plist"];
  NSMutableDictionary *info = [NSMutableDictionary dictionary];
  NSData *icon = BlueIdentityIcon(app, 128);

  [fm createDirectoryAtPath: resources withIntermediateDirectories: YES
                 attributes: nil error: NULL];
  [fm removeFileAtPath: tool handler: nil];
  if (![fm copyPath: [[NSBundle mainBundle] pathForResource: @"BlueStandIn"
                                                     ofType: nil]
             toPath: tool handler: nil])
    {
      return nil;
    }

  if (icon != nil)
    {
      NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes: NULL pixelsWide: 128 pixelsHigh: 128
        bitsPerSample: 8 samplesPerPixel: 4 hasAlpha: YES isPlanar: NO
        colorSpaceName: NSCalibratedRGBColorSpace
        bitmapFormat: NSAlphaNonpremultipliedBitmapFormat
        bytesPerRow: 128 * 4 bitsPerPixel: 32];
      unsigned char *to = [rep bitmapData];
      const uint32_t *from = [icon bytes];

      for (int i = 0; i < 128 * 128; i++, to += 4)
        {
          to[0] = from[i] >> 16;
          to[1] = from[i] >> 8;
          to[2] = from[i];
          to[3] = from[i] >> 24;
        }
      [[rep TIFFRepresentation] writeToFile: [resources
        stringByAppendingPathComponent: @"Icon.tiff"] atomically: YES];
      [info setObject: @"Icon.tiff" forKey: @"NSIcon"];
    }
  [info setObject: name forKey: @"ApplicationName"];
  [info setObject: name forKey: @"NSExecutable"];
  NSString *path = [NSString stringWithCString: app->path
                             encoding: NSMacOSRomanStringEncoding];

  if ([path length] > 0)
    {
      [info setObject: path forKey: @"BlueGuestPath"];
    }
  [info setObject: [[NSBundle mainBundle] bundlePath] forKey: @"BlueApplication"];
  /* Which documents a program reads is the guest's to say, so a dock that
     asks the bundle first must let any file through. */
  [info setObject: [NSArray arrayWithObject:
      [NSDictionary dictionaryWithObject: [NSArray arrayWithObject: @"*"]
                                  forKey: @"NSUnixExtensions"]]
           forKey: @"NSTypes"];
  [info addEntriesFromDictionary: environment];
  [info writeToFile: infoPath atomically: YES];
  return tool;
}

- (void) listenTo: (NSFileHandle *)output
{
  [[NSNotificationCenter defaultCenter] addObserver: self
    selector: @selector(heard:)
        name: NSFileHandleReadCompletionNotification object: output];
  [output readInBackgroundAndNotify];
}

- (BlueStandInTask *) standInFor: (const BlueEmuApp *)app
{
  NSString *name = BlueIdentityName(app);

  /* The Dock may keep one of this name for another environment. */
  if (name != nil && [self isName: name takenFrom: environment])
    {
      name = [NSString stringWithFormat: @"%@ (%@)", name,
                       BlueEnvironmentTitle(environment)];
    }
  NSString *tool = name ? [self bundleFor: app named: name] : nil;

  if (tool == nil)
    {
      return nil;
    }
  NSString *guest = [NSString stringWithCString: app->name
                              encoding: NSMacOSRomanStringEncoding];
  NSString *path = [NSString stringWithCString: app->path
                             encoding: NSMacOSRomanStringEncoding];

  /* One the Dock has started already stands for it now. */
  for (NSUInteger i = 0; i < [opening count]; i++)
    {
      BlueStandInTask *waiting = [opening objectAtIndex: i];

      if ([waiting.path caseInsensitiveCompare: path] == NSOrderedSame)
        {
          waiting.program = app->id;
          waiting.name = guest;
          [opening removeObjectAtIndex: i];
          [self front: waiting];
          [self openFiles: waiting];
          return waiting;
        }
    }
  NSTask *task = [[NSTask alloc] init];
  NSMutableDictionary *variables = [[[NSProcessInfo processInfo]
                                        environment] mutableCopy];

  [variables setObject: @"1" forKey: @"BLUE_STAND_IN"];
  [task setLaunchPath: tool];
  [task setEnvironment: variables];
  [task setStandardInput: [NSPipe pipe]];
  [task setStandardOutput: [NSPipe pipe]];
  @try
    {
      [task launch];
    }
  @catch (NSException *e)
    {
      NSLog(@"Blue: no Dock icon for %@: %@", name, [e reason]);
      return nil;
    }

  BlueStandInTask *standIn = [[BlueStandInTask alloc] init];

  standIn.program = app->id;
  standIn.name = guest;
  standIn.path = path;
  if (asked != nil && [asked caseInsensitiveCompare: path] == NSOrderedSame)
    {
      asked = nil;
      [self performSelector: @selector(front:) withObject: standIn
                 afterDelay: 1];
    }
  standIn.task = task;
  standIn.pid = [task processIdentifier];
  standIn.input = [[task standardInput] fileHandleForWriting];
  standIn.output = [[task standardOutput] fileHandleForReading];
  [self listenTo: standIn.output];
  return standIn;
}

/*
 * What a stand-in the Dock started says first: its process, and where in the
 * guest its program is, each on a line.
 */
- (void) answer
{
  int fd;

  while (listening >= 0 && (fd = accept(listening, NULL, NULL)) >= 0)
    {
      fcntl(fd, F_SETFD, FD_CLOEXEC);
      [calling addObject: @{ @"fd": @(fd), @"said": [NSMutableData data] }];
    }
  for (NSDictionary *caller in [calling copy])
    {
      int from = [[caller objectForKey: @"fd"] intValue];
      NSMutableData *said = [caller objectForKey: @"said"];
      char buffer[1024];
      ssize_t n = recv(from, buffer, sizeof(buffer), MSG_DONTWAIT);

      if (n > 0)
        {
          [said appendBytes: buffer length: n];
        }
      NSArray *lines = [[[NSString alloc] initWithData: said
                           encoding: NSUTF8StringEncoding]
                         componentsSeparatedByString: @"\n"];

      if ([lines count] >= 5)
        {
          [calling removeObject: caller];
          /* What it wrote after saying who it is: files to open. */
          NSArray *more = [lines subarrayWithRange:
            NSMakeRange(4, [lines count] - 4)];

          [self open: [lines objectAtIndex: 1]
                  in: @{ BlueEnvironmentBackend: [lines objectAtIndex: 2],
                         BlueEnvironmentSystem: [lines objectAtIndex: 3] }
                 for: from pid: [[lines objectAtIndex: 0] intValue]
                said: [more componentsJoinedByString: @"\n"]];
        }
      else if (n == 0 || (n < 0 && errno != EAGAIN) || [said length] > 4096)
        {
          [calling removeObject: caller];
          close(from);
        }
    }
}

- (void) open: (NSString *)path in: (NSDictionary *)wanted
          for: (int)fd pid: (pid_t)pid said: (NSString *)said
{
  /* A bundle from before environments were recorded says nothing. */
  if ([[wanted objectForKey: BlueEnvironmentBackend] length] > 0
      && ![wanted isEqual: environment])
    {
      close(fd);
      [[NSNotificationCenter defaultCenter]
        postNotificationName: BlueStandInsSwitch object: self
                    userInfo: @{ @"environment": wanted, @"path": path }];
      return;
    }

  NSData *mac = [path dataUsingEncoding: NSMacOSRomanStringEncoding
                   allowLossyConversion: NO];
  NSFileHandle *handle = [[NSFileHandle alloc] initWithFileDescriptor: fd
                                               closeOnDealloc: YES];
  BlueStandInTask *standIn = [[BlueStandInTask alloc] init];

  standIn.path = path;
  standIn.pid = pid;
  standIn.input = standIn.output = handle;
  standIn.asked = [NSDate timeIntervalSinceReferenceDate];
  for (BlueStandInTask *other in [standIns allValues])
    {
      if (other.ended == 0
          && [other.path caseInsensitiveCompare: path] == NSOrderedSame)
        {
          /* It runs, with an icon already. */
          [self front: other];
          [self standIn: other
                   sent: [said dataUsingEncoding: NSUTF8StringEncoding]];
          [self end: standIn];
          return;
        }
    }
  if (mac == nil || [mac length] == 0 || [mac length] > 255)
    {
      [self end: standIn];
      return;
    }
  NSMutableData *name = [mac mutableCopy];

  [name appendBytes: "" length: 1];
  [[NSNotificationCenter defaultCenter]
    postNotificationName: BlueStandInsUsed object: self];
  blueEmu->Open([name bytes]);
  /* Where the guest does not say what runs, there is nothing to stand for. */
  if (blueEmu->Apps == NULL)
    {
      [self end: standIn];
      return;
    }
  [opening addObject: standIn];
  [self standIn: standIn sent: [said dataUsingEncoding: NSUTF8StringEncoding]];
  [self listenTo: handle];
}

- (void) heard: (NSNotification *)note
{
  NSData *data = [[note userInfo]
                   objectForKey: NSFileHandleNotificationDataItem];

  for (BlueStandInTask *standIn in [[standIns allValues]
                                     arrayByAddingObjectsFromArray: opening])
    {
      if (standIn.output != [note object] || standIn.ended != 0)
        {
          continue;
        }
      if ([data length] == 0)
        {
          /* It has been quit, or has crashed. */
          [self end: standIn];
          standIn.ended = [NSDate timeIntervalSinceReferenceDate];
          [opening removeObject: standIn];
          return;
        }
      [self standIn: standIn sent: data];
      [[note object] readInBackgroundAndNotify];
      return;
    }
}

- (void) tick: (NSTimer *)tick
{
  static BlueEmuApp apps[BlueEmuAppMax];
  int n = blueEmu->Apps ? blueEmu->Apps(apps, BlueEmuAppMax) : 0;
  NSMutableSet *now = [NSMutableSet set];
  NSTimeInterval time = [NSDate timeIntervalSinceReferenceDate];

  [self answer];
  if (dpy != NULL)
    {
      [self follow];
    }
  BlueIdentityApps(apps, n);
  /* The guest has had time: it could not open this one, and has said so. */
  for (BlueStandInTask *standIn in [opening copy])
    {
      if (time - standIn.asked > Opening)
        {
          [self end: standIn];
          [opening removeObject: standIn];
        }
    }
  for (int i = 0; i < n; i++)
    {
      NSNumber *key = @(apps[i].id);
      BlueStandInTask *standIn = [standIns objectForKey: key];

      [now addObject: key];
      /* The Finder is part of the desktop, as Workspace is: its windows get
         its icon, the Dock none. */
      if (apps[i].finder)
        {
          continue;
        }
      /* One that is gone while its program runs on comes back, for a
         program that did not quit when asked. */
      if (standIn != nil && (standIn.ended == 0 || time - standIn.ended < 10))
        {
          continue;
        }
      standIn = [self standInFor: &apps[i]];
      if (standIn != nil)
        {
          [standIns setObject: standIn forKey: key];
        }
    }
  for (NSNumber *key in [standIns allKeys])
    {
      if (![now containsObject: key])
        {
          BlueStandInTask *standIn = [standIns objectForKey: key];

          if (standIn.ended == 0)
            {
              [self end: standIn];
            }
          [standIns removeObjectForKey: key];
        }
    }
}
@end
