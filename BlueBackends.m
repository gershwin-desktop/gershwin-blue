/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueBackends.h"
#import "BlueGuest.h"

NSString * const BlueBackendDefault = @"BlueBackend";

const BlueEmuAPI *blueEmu;

static NSString *Folder(void)
{
  return [[[NSBundle mainBundle] resourcePath]
           stringByAppendingPathComponent: @"Backends"];
}

NSArray *BlueBackendNames(void)
{
  NSMutableArray *names = [NSMutableArray array];

  for (NSString *file in [[NSFileManager defaultManager]
                           directoryContentsAtPath: Folder()])
    {
      if ([[file pathExtension] isEqualToString: @"backend"])
        {
          [names addObject: [file stringByDeletingPathExtension]];
        }
    }
  [names sortUsingSelector: @selector(compare:)];
  return names;
}

static NSString *SystemKey(NSString *backend)
{
  return [@"BlueSystem-" stringByAppendingString: backend];
}

NSString *BlueSystemDefault(id<BlueBackend> backend)
{
  return SystemKey([backend name]);
}

/* The version a system's title ends in, "0" where it has none that counts. */
static NSString *Version(NSString *title)
{
  return [title hasPrefix: @"Mac OS "] || [title hasPrefix: @"System "]
    ? [[title componentsSeparatedByString: @" "] lastObject] : @"0";
}

NSArray *BlueStartupSystems(void)
{
  /* The order is that of choice where several can start a system. */
  NSArray *order = @[ @"SheepRazor", @"DingusPPC", @"BasiliskII", @"MiniVMac",
                      @"Previous", @"Executor2000" ];
  NSDictionary *runsOn = @{
    @"SheepRazor": @"PowerPC (SheepRazor)",
    @"DingusPPC": @"PowerPC G3 (DingusPPC)",
    @"BasiliskII": @"68k (Basilisk II)",
    @"MiniVMac": @"68k (Mini vMac)",
    @"Previous": @"68k (Previous)",
    @"Executor2000": @"68k (Executor 2000)" };
  NSMutableArray *names = [NSMutableArray array];
  NSMutableArray *all = [NSMutableArray array];

  for (NSString *name in order)
    {
      if ([BlueBackendNames() containsObject: name])
        {
          [names addObject: name];
        }
    }
  for (NSString *name in BlueBackendNames())
    {
      if (![order containsObject: name])
        {
          [names addObject: name];
        }
    }
  for (NSString *name in names)
    {
      /* Read without loading its code: only one backend can be loaded. */
      NSBundle *bundle = [NSBundle bundleWithPath: [Folder()
        stringByAppendingPathComponent:
          [name stringByAppendingPathExtension: @"backend"]]];
      NSArray *systems = [[bundle infoDictionary]
                           objectForKey: @"BlueSystems"];

      for (NSString *system in [systems count] ? systems : @[ name ])
        {
          /* A bare number is a version of the Mac's system. */
          NSString *title = [system intValue] == 0 ? system
            : [([system compare: @"7.6" options: NSNumericSearch]
                 == NSOrderedAscending ? @"System " : @"Mac OS ")
                stringByAppendingString: system];
          NSMutableDictionary *entry = [NSMutableDictionary
            dictionaryWithObjectsAndKeys: title, @"title", name, @"backend",
              [runsOn objectForKey: name] ?: name, @"runsOn", nil];

          if ([systems count] > 1)
            {
              [entry setObject: system forKey: @"system"];
            }
          /* System 7.5.5 is at home on a 68k Mac, so that comes first. */
          NSUInteger at = [all count];
          for (NSUInteger i = 0; i < [all count]; i++)
            {
              if ([[[all objectAtIndex: i] objectForKey: @"title"]
                    isEqualToString: title])
                {
                  at = [name isEqualToString: @"BasiliskII"]
                    && [system isEqualToString: @"7.5.5"] ? i : i + 1;
                  if (at == i)
                    {
                      break;
                    }
                }
            }
          [all insertObject: entry atIndex: at];
        }
    }
  /* Newest first; what has no version keeps its place after the rest. */
  [all sortWithOptions: NSSortStable usingComparator: ^(id a, id b) {
      return [Version([b objectForKey: @"title"])
               compare: Version([a objectForKey: @"title"])
               options: NSNumericSearch];
    }];
  return all;
}

void BlueChooseStartupSystem(NSDictionary *system)
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSString *backend = [system objectForKey: @"backend"];

  /* Else one this Blue was started with would go on hiding the choice. */
  NSMutableDictionary *arguments
    = [[defaults volatileDomainForName: NSArgumentDomain] mutableCopy];

  [arguments removeObjectForKey: BlueBackendDefault];
  [arguments removeObjectForKey: SystemKey(backend)];
  [defaults removeVolatileDomainForName: NSArgumentDomain];
  [defaults setVolatileDomain: arguments ?: @{} forName: NSArgumentDomain];
  [defaults setObject: backend forKey: BlueBackendDefault];
  if ([system objectForKey: @"system"] != nil)
    {
      [defaults setObject: [system objectForKey: @"system"]
                   forKey: SystemKey(backend)];
    }
}

NSArray *BlueBackendSystems(id<BlueBackend> backend)
{
  return [backend respondsToSelector: @selector(systems)] ? [backend systems]
                                                          : @[];
}

NSString *BlueBackendSystem(id<BlueBackend> backend)
{
  NSArray *systems = BlueBackendSystems(backend);
  NSString *chosen = [[NSUserDefaults standardUserDefaults]
                       stringForKey: BlueSystemDefault(backend)];

  return [systems containsObject: chosen] ? chosen : [systems firstObject];
}

id<BlueBackend> BlueBackendLoad(void)
{
  NSArray *names = BlueBackendNames();
  NSString *name = [[NSUserDefaults standardUserDefaults]
                     stringForKey: BlueBackendDefault];

  if (![names containsObject: name])
    {
      name = [names containsObject: @"SheepRazor"] ? @"SheepRazor"
                                                   : [names firstObject];
    }
  if (name == nil)
    {
      return nil;
    }
  NSBundle *bundle = [NSBundle bundleWithPath: [Folder()
    stringByAppendingPathComponent:
      [name stringByAppendingPathExtension: @"backend"]]];
  id<BlueBackend> backend = [[[bundle principalClass] alloc] init];

  blueEmu = [backend emulator];
  if (blueEmu == NULL)
    {
      NSLog(@"Blue: the backend %@ did not load", name);
      return nil;
    }
  if ([backend respondsToSelector: @selector(useSystem:)])
    {
      [backend useSystem: BlueBackendSystem(backend)];
    }
  if ([backend respondsToSelector: @selector(useDensity:)])
    {
      [backend useDensity: MAX(1, (int)ceil(BlueScale() - 0.01))];
    }
  return backend;
}
