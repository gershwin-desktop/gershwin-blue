/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The Dock shows applications, so each program running in the guest gets one
 * to stand for it: a bundle with its name and icon around the BlueStandIn
 * tool (StandIn/main.m), running for as long as the program does.
 */

#import "BlueStandIns.h"
#import "BlueBackends.h"
#import "BlueGuest.h"
#import "BlueGuestMenus.h"
#import "BlueWindows.h"

#include <X11/Xatom.h>
#include <X11/Xlib.h>

/* One program's stand-in. */
@interface BlueStandInTask : NSObject
@property uint64_t program;
@property (copy) NSString *name;     /* as the guest calls it */
@property (strong) NSTask *task;
@property NSTimeInterval ended;      /* 0 while it runs */
@end

@implementation BlueStandInTask
@end

@implementation BlueStandIns
{
  BlueWindows *windows;
  NSMutableDictionary *standIns;     /* by program number */
  NSTimer *timer;
  NSString *folder;
  Display *dpy;
}

- (instancetype) initWithWindows: (BlueWindows *)shown
{
  if ((self = [super init]))
    {
      windows = shown;
      standIns = [[NSMutableDictionary alloc] init];
      folder = [[NSSearchPathForDirectoriesInDomains(NSCachesDirectory,
                   NSUserDomainMask, YES) firstObject]
                 stringByAppendingPathComponent: @"Blue/StandIns"];
    }
  return self;
}

- (void) start
{
  if (blueEmu->Apps == NULL)
    {
      return;
    }
  [[NSFileManager defaultManager] removeFileAtPath: folder handler: nil];
  dpy = XOpenDisplay(NULL);
  if (dpy != NULL)
    {
      XSelectInput(dpy, DefaultRootWindow(dpy), PropertyChangeMask);
    }
  timer = [NSTimer scheduledTimerWithTimeInterval: 0.5 target: self
    selector: @selector(tick:) userInfo: nil repeats: YES];
}

- (void) stop
{
  [timer invalidate];
  for (BlueStandInTask *standIn in [standIns allValues])
    {
      [self end: standIn];
    }
  [standIns removeAllObjects];
  if (dpy != NULL)
    {
      XCloseDisplay(dpy);
      dpy = NULL;
    }
}

- (void) front: (BlueStandInTask *)standIn
{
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
          if (standIn.ended == 0 && [[standIn task] processIdentifier] == pid)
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

/* The end of its input is what tells it to go. */
- (void) end: (BlueStandInTask *)standIn
{
  [[NSNotificationCenter defaultCenter] removeObserver: self
    name: NSFileHandleReadCompletionNotification
    object: [[[standIn task] standardOutput] fileHandleForReading]];
  [[[[standIn task] standardInput] fileHandleForWriting] closeFile];
}

/* A bundle for the program, and where in it the tool is. */
- (NSString *) bundleFor: (const BlueEmuApp *)app named: (NSString *)name
{
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *bundle = [folder stringByAppendingPathComponent:
    [name stringByAppendingPathExtension: @"app"]];
  NSString *resources = [bundle stringByAppendingPathComponent: @"Resources"];
  NSString *tool = [bundle stringByAppendingPathComponent: name];
  NSMutableDictionary *info = [NSMutableDictionary dictionary];
  BOOL icon = NO;

  [fm createDirectoryAtPath: resources withIntermediateDirectories: YES
                 attributes: nil error: NULL];
  [fm removeFileAtPath: tool handler: nil];
  if (![fm copyPath: [[NSBundle mainBundle] pathForResource: @"BlueStandIn"
                                                     ofType: nil]
             toPath: tool handler: nil])
    {
      return nil;
    }

  for (int i = 0; i < 32 * 32 && !icon; i++)
    {
      icon = app->icon[i] != 0;
    }
  if (icon)
    {
      /* Four times as large, so that its pixels stay sharp. */
      NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes: NULL pixelsWide: 128 pixelsHigh: 128
        bitsPerSample: 8 samplesPerPixel: 4 hasAlpha: YES isPlanar: NO
        colorSpaceName: NSCalibratedRGBColorSpace bytesPerRow: 128 * 4
        bitsPerPixel: 32];
      unsigned char *to = [rep bitmapData];

      for (int y = 0; y < 128; y++)
        {
          for (int x = 0; x < 128; x++, to += 4)
            {
              uint32_t argb = app->icon[y / 4 * 32 + x / 4];

              to[0] = argb >> 16;
              to[1] = argb >> 8;
              to[2] = argb;
              to[3] = argb >> 24;
            }
        }
      [[rep TIFFRepresentation] writeToFile: [resources
        stringByAppendingPathComponent: @"Icon.tiff"] atomically: YES];
      [info setObject: @"Icon.tiff" forKey: @"NSIcon"];
    }
  [info setObject: name forKey: @"ApplicationName"];
  [info setObject: name forKey: @"NSExecutable"];
  [info writeToFile: [resources stringByAppendingPathComponent:
                       @"Info-gnustep.plist"] atomically: YES];
  return tool;
}

- (BlueStandInTask *) standInFor: (const BlueEmuApp *)app
{
  NSString *guest = [NSString stringWithCString: app->name
                              encoding: NSMacOSRomanStringEncoding];
  NSString *name = [guest stringByReplacingOccurrencesOfString: @"/"
                                                    withString: @":"];

  if ([name length] == 0 || [name hasPrefix: @"."])
    {
      return nil;
    }
  /* The desktop tells applications apart by name. */
  if ([[NSWorkspace sharedWorkspace] fullPathForApplication: name] != nil)
    {
      name = [name stringByAppendingString: @" (Blue)"];
    }
  NSString *tool = [self bundleFor: app named: name];

  if (tool == nil)
    {
      return nil;
    }
  NSTask *task = [[NSTask alloc] init];
  NSMutableDictionary *environment = [[[NSProcessInfo processInfo]
                                        environment] mutableCopy];

  [environment setObject: @"1" forKey: @"BLUE_STAND_IN"];
  [task setLaunchPath: tool];
  [task setEnvironment: environment];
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
  NSFileHandle *output = [[task standardOutput] fileHandleForReading];

  standIn.program = app->id;
  standIn.name = guest;
  standIn.task = task;
  [[NSNotificationCenter defaultCenter] addObserver: self
    selector: @selector(heard:)
        name: NSFileHandleReadCompletionNotification object: output];
  [output readInBackgroundAndNotify];
  return standIn;
}

- (void) heard: (NSNotification *)note
{
  NSData *data = [[note userInfo]
                   objectForKey: NSFileHandleNotificationDataItem];

  for (NSNumber *key in [standIns allKeys])
    {
      BlueStandInTask *standIn = [standIns objectForKey: key];

      if ([[[standIn task] standardOutput] fileHandleForReading]
          != [note object])
        {
          continue;
        }
      if ([data length] == 0)
        {
          /* It has been quit, or has crashed. */
          [self end: standIn];
          standIn.ended = [NSDate timeIntervalSinceReferenceDate];
          return;
        }
      NSString *said = [[NSString alloc] initWithData: data
                                             encoding: NSASCIIStringEncoding];

      if ([said rangeOfString: @"quit"].length)
        {
          [self front: standIn];
          blueEmu->QuitApp(standIn.program);
        }
      [[note object] readInBackgroundAndNotify];
      return;
    }
}

- (void) tick: (NSTimer *)tick
{
  static BlueEmuApp apps[BlueEmuAppMax];
  int n = blueEmu->Apps(apps, BlueEmuAppMax);
  NSMutableSet *now = [NSMutableSet set];
  NSTimeInterval time = [NSDate timeIntervalSinceReferenceDate];

  if (dpy != NULL)
    {
      [self follow];
    }
  for (int i = 0; i < n; i++)
    {
      NSNumber *key = @(apps[i].id);
      BlueStandInTask *standIn = [standIns objectForKey: key];

      [now addObject: key];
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
