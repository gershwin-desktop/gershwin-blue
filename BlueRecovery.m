/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueRecovery.h"
#import "BlueInstances.h"

/* One for each environment, as several may run. */
static NSString *ResetDefault(void)
{
  return [@"BlueResetDisk-"
           stringByAppendingString: BlueInstanceBackend()];
}

BOOL BlueRecoveryConfirmReset(BlueDownload *files)
{
  NSString *source = [files canRestore]
    ? NSLocalizedString(@"A fresh one is made from the copy kept on this "
                        @"computer.", @"")
    : NSLocalizedString(@"A fresh one has to be downloaded, so this computer "
                        @"needs to be online.", @"");

  /* Return keeps the disk. */
  return NSRunAlertPanel(NSLocalizedString(@"Reset the system disk?", @""),
    @"%@",
    NSLocalizedString(@"Cancel", @""), NSLocalizedString(@"Reset", @""), nil,
    [NSString stringWithFormat: @"%@ %@",
      NSLocalizedString(@"Programs, settings and files kept on the system disk "
                        @"leave it; the old disk goes to the Trash. Your files "
                        @"on this computer are not touched.", @""),
      source]) == NSAlertAlternateReturn;
}

BlueRecoveryChoice BlueRecoveryAsk(BOOL whileStarting, BlueDownload *files)
{
  NSString *text = whileStarting
    ? NSLocalizedString(@"It stopped while starting. Try to restart it. If "
                        @"that happens again, a fresh system disk may help.", @"")
    : NSLocalizedString(@"Changes that had not been saved in its programs are "
                        @"lost. Your files on this computer are safe.", @"");

  [NSApp activateIgnoringOtherApps: YES];
  NSLog(@"Blue: the guest stopped unexpectedly");
  while (YES)
    {
      NSInteger choice = NSRunAlertPanel(
        NSLocalizedString(@"The Blue Environment stopped unexpectedly", @""),
        @"%@", NSLocalizedString(@"Restart", @""),
        NSLocalizedString(@"Quit", @""),
        [files hasDisks] ? NSLocalizedString(@"Reset Disk...", @"") : nil, text);

      if (choice == NSAlertDefaultReturn)
        {
          return BlueRecoveryRestart;
        }
      if (choice != NSAlertOtherReturn)
        {
          return BlueRecoveryQuit;
        }
      if (BlueRecoveryConfirmReset(files))
        {
          return BlueRecoveryReset;
        }
    }
}

void BlueRecoveryWantReset(void)
{
  [[NSUserDefaults standardUserDefaults] setBool: YES forKey: ResetDefault()];
  [[NSUserDefaults standardUserDefaults] synchronize];
}

BOOL BlueRecoveryTakeReset(void)
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  BOOL wanted = [defaults boolForKey: ResetDefault()];

  if (wanted)
    {
      [defaults removeObjectForKey: ResetDefault()];
      [defaults synchronize];
    }
  return wanted;
}
