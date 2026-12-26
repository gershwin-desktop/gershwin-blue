/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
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

NSString *BlueSystemDefault(id<BlueBackend> backend)
{
  return [@"BlueSystem-" stringByAppendingString: [backend name]];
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
