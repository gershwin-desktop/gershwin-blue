/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#pragma once

#include <sound/sounddriver.h>

#include <alsa/asoundlib.h>

#include <condition_variable>
#include <mutex>
#include <thread>

/* Sound through ALSA: a thread asks the guest for each buffer by interrupt
   and plays it. */
class BlueSound : public Executor::SoundDriver
{
public:
    bool sound_init() override;
    void sound_shutdown() override;
    bool sound_works() override { return pcm_ != nullptr; }
    bool sound_silent() override { return false; }
    void sound_go() override;
    void sound_stop() override {}
    Executor::HungerInfo HungerStart() override;
    void HungerFinish() override;

private:
    enum { Samples = 1024, Rate = 22255 };
    enum class State { none, empty, full };

    void play();

    snd_pcm_t *pcm_ = nullptr;
    bool playing_ = false;
    std::mutex mutex_;
    std::condition_variable changed_;
    State state_ = State::none;
    Executor::snd_time time_ = 0;
    unsigned char buffer_[Samples];
};
