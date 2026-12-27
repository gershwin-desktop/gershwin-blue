/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

#import "BlueLog.h"

#include <fcntl.h>
#include <unistd.h>

static NSString *current, *previous;

void BlueLogStart(NSString *folder)
{
  NSFileManager *files = [NSFileManager defaultManager];

  current = [folder stringByAppendingPathComponent: @"Blue.log"];
  previous = [folder stringByAppendingPathComponent: @"Blue (previous).log"];
  if (isatty(STDERR_FILENO))
    {
      return;
    }
  [files createDirectoryAtPath: folder withIntermediateDirectories: YES
                    attributes: nil error: NULL];
  [files removeItemAtPath: previous error: NULL];
  [files moveItemAtPath: current toPath: previous error: NULL];

  int log = open([current fileSystemRepresentation],
                 O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);

  if (log >= 0)
    {
      dup2(log, STDOUT_FILENO);
      dup2(log, STDERR_FILENO);
      close(log);
    }
}

void BlueLogShow(void)
{
  NSFileManager *files = [NSFileManager defaultManager];
  NSString *log = [files fileExistsAtPath: current] ? current : previous;

  if (![[NSWorkspace sharedWorkspace] openFile: log
                               withApplication: @"TextEdit"])
    {
      [[NSWorkspace sharedWorkspace] openFile: log];
    }
}
