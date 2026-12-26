/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include <base/common.h>
#include <base/m68kint.h>

#include "sound.h"

#include <cstring>

using namespace Executor;

bool BlueSound::sound_init()
{
    if(snd_pcm_open(&pcm_, "default", SND_PCM_STREAM_PLAYBACK, 0) < 0)
    {
        pcm_ = nullptr;
        return false;
    }
    if(snd_pcm_set_params(pcm_, SND_PCM_FORMAT_U8, SND_PCM_ACCESS_RW_INTERLEAVED,
                          1, Rate, 1, 100000) < 0)
    {
        snd_pcm_close(pcm_);
        pcm_ = nullptr;
        return false;
    }
    syn68k_addr_t callback = callback_install(sound_callback, nullptr);
    *(GUEST<syn68k_addr_t> *)SYN68K_TO_US(M68K_SOUND_VECTOR * 4) = callback;
    return true;
}

/* The process ends right after, which stops the thread and closes. */
void BlueSound::sound_shutdown()
{
}

void BlueSound::sound_go()
{
    if(pcm_ && !playing_)
    {
        playing_ = true;
        std::thread([this] { play(); }).detach();
    }
}

void BlueSound::play()
{
    for(;;)
    {
        {
            std::unique_lock lock(mutex_);

            state_ = State::empty;
            interrupt_generate(M68K_SOUND_PRIORITY);
            changed_.notify_all();
            changed_.wait(lock, [this] { return state_ == State::full; });
            state_ = State::none;
        }
        snd_pcm_sframes_t n = snd_pcm_writei(pcm_, buffer_, Samples);
        if(n < 0)
            snd_pcm_recover(pcm_, n, 1);
    }
}

HungerInfo BlueSound::HungerStart()
{
    std::unique_lock lock(mutex_);

    changed_.wait(lock, [this] { return state_ == State::empty; });

    HungerInfo info;

    std::memset(buffer_, 0x80, sizeof(buffer_));
    info.buf = buffer_;
    info.bufsize = Samples;
    info.rate = Rate;
    info.t2 = time_;
    info.t3 = time_ + Samples;
    return info;
}

void BlueSound::HungerFinish()
{
    std::lock_guard lock(mutex_);

    time_ += Samples;
    state_ = State::full;
    changed_.notify_all();
}
