/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/* The guest's sound, through ALSA.  snd_pcm_writei is the one the emulator
   process exports, which can mute it. */

#include "shared.h"

#include <alsa/asoundlib.h>

bool BluePlay(const uint8_t *data, uint32_t frames)
{
  static snd_pcm_t *pcm;
  static bool failed;

  if (!pcm && !failed)
    {
      if (snd_pcm_open(&pcm, "default", SND_PCM_STREAM_PLAYBACK,
                       SND_PCM_NONBLOCK) < 0)
        {
          pcm = nullptr;
          failed = true;
        }
      else if (snd_pcm_set_params(pcm, SND_PCM_FORMAT_S16_BE,
                                  SND_PCM_ACCESS_RW_INTERLEAVED, 2, 48000,
                                  1, 100000) < 0)
        {
          snd_pcm_close(pcm);
          pcm = nullptr;
          failed = true;
        }
    }
  if (!pcm)
    {
      return true;              /* nothing to play it on: it is over */
    }

  snd_pcm_sframes_t n = snd_pcm_writei(pcm, data, frames);

  if (n == -EAGAIN)
    {
      return false;
    }
  if (n < 0)
    {
      snd_pcm_recover(pcm, n, 1);
      return false;
    }
  return true;
}
