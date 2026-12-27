/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueEnvironment.h"

NSString * const BlueEnvironmentBackend = @"BlueBackend";
NSString * const BlueEnvironmentSystem = @"BlueSystem";

NSDictionary *BlueEnvironmentOf(id<BlueBackend> backend)
{
  return @{ BlueEnvironmentBackend: [backend name],
            BlueEnvironmentSystem: BlueBackendSystem(backend) ?: @"" };
}

NSString *BlueEnvironmentTitle(NSDictionary *environment)
{
  NSString *backend = [environment objectForKey: BlueEnvironmentBackend];
  NSString *system = [environment objectForKey: BlueEnvironmentSystem];

  for (NSDictionary *known in BlueStartupSystems())
    {
      NSString *its = [known objectForKey: @"system"];

      if ([[known objectForKey: @"backend"] isEqualToString: backend]
          && (its == nil || [its isEqualToString: system]))
        {
          return [known objectForKey: @"title"];
        }
    }
  return [system length] ? system : backend;
}

NSArray *BlueEnvironmentArguments(NSDictionary *environment)
{
  NSString *backend = [environment objectForKey: BlueEnvironmentBackend];
  NSString *system = [environment objectForKey: BlueEnvironmentSystem];
  NSMutableArray *arguments = [NSMutableArray arrayWithObjects:
    @"-BlueBackend", backend, nil];

  if ([system length] > 0)
    {
      [arguments addObject: [@"-BlueSystem-" stringByAppendingString: backend]];
      [arguments addObject: system];
    }
  return arguments;
}

NSArray *BlueEnvironmentStripped(NSArray *arguments)
{
  NSMutableArray *kept = [NSMutableArray array];

  for (NSUInteger i = 0; i < [arguments count]; i++)
    {
      NSString *argument = [arguments objectAtIndex: i];

      if ([argument isEqualToString: @"-BlueBackend"]
          || [argument isEqualToString: @"-BlueOpen"]
          || [argument hasPrefix: @"-BlueSystem-"])
        {
          i++;                                /* and its value */
          continue;
        }
      [kept addObject: argument];
    }
  return kept;
}
