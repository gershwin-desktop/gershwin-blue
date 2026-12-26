/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueSetup.h"
#import "BlueRecovery.h"

static void Fetch(BlueDownload *download, BlueStartup *window,
                  NSString *question, void (^ready)(void))
{
  NSString *space = [download spaceProblem];

  if (space != nil)
    {
      [window ask: NSLocalizedString(@"There is not enough free space", @"")
           detail: space
           button: NSLocalizedString(@"Try Again", @"")
             then: ^{ Fetch(download, window, question, ready); }];
      return;
    }
  [download start: ^(NSString *status, double fraction) {
      [window show: status fraction: fraction];
    } done: ^(NSString *error) {
      if (error == nil)
        {
          ready();
          return;
        }
      [window ask: NSLocalizedString(@"Setting up did not finish", @"")
           detail: [error stringByAppendingFormat: @"\n\n%@",
             NSLocalizedString(@"What has been downloaded is kept.", @"")]
           button: NSLocalizedString(@"Try Again", @"")
             then: ^{ Fetch(download, window, question, ready); }];
    }];
}

void BlueSetUp(BlueDownload *download, BlueStartup *window, NSString *question,
               void (^ready)(void))
{
  if (BlueRecoveryTakeReset())
    {
      [download resetDisks];
    }
  if (![download needed])
    {
      ready();
      return;
    }
  /* Nothing to ask when it is all here already. */
  if ([download bytesToFetch] == 0)
    {
      Fetch(download, window, question, ready);
      return;
    }
  [window ask: NSLocalizedString(@"Set up the Blue Environment", @"")
       detail: [question stringByAppendingFormat: @"\n\n%@",
         NSLocalizedString(@"You can stop at any time; the download goes on "
                           @"from there the next time.", @"")]
       button: NSLocalizedString(@"Download", @"")
         then: ^{ Fetch(download, window, question, ready); }];
}
