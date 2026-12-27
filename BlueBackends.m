/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueBackends.h"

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

NSArray *BlueStartupSystems(void)
{
  NSMutableArray *all = [NSMutableArray array];

  /* PowerPC, then 68k, then the rest; names not listed come last. */
  NSArray *order = @[ @"SheepRazor", @"DingusPPC", @"BasiliskII", @"MiniVMac",
                      @"Previous", @"Executor2000" ];
  NSMutableArray *names = [NSMutableArray array];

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

      if ([systems count] == 0)
        {
          [all addObject: @{ @"title": name, @"backend": name }];
        }
      for (NSString *system in systems)
        {
          /* A bare number is a version of the system SheepRazor runs. */
          NSString *title = [system intValue] > 0
            ? [@"Mac OS " stringByAppendingString: system] : system;

          [all addObject: [systems count] > 1
            ? @{ @"title": title, @"backend": name, @"system": system }
            : @{ @"title": title, @"backend": name }];
        }
    }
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
  return backend;
}
