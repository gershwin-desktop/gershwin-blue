/*
 * Copyright (c) 2026 Simon Peter
 * Driver interface parts follow DingusPPC,
 * (C) 2018-26 The DingusPPC Development Team.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* DingusPPC's sound output on ALSA's "default" device.  A thread pulls the
   guest's sound DMA and writes it to the device, which sets the pace; with no
   device the data is thrown away at the same pace, as the guest waits for its
   DMA to move. */

#include <core/memaccess.h>
#include <devices/common/dmacore.h>
#include <devices/sound/soundserver.h>

#include <alsa/asoundlib.h>
#include <atomic>
#include <thread>
#include <unistd.h>
#include <vector>

class SoundServer::Impl {
public:
    std::thread thread;
    std::atomic<bool> quit{false};
    DmaOutChannel *dma = nullptr;
    unsigned rate = 44100;

    void stream();
    void stop();
};

static const int BlockFrames = 512;

void SoundServer::Impl::stream()
{
    snd_pcm_t *pcm = nullptr;
    std::vector<int16_t> block;

    if (snd_pcm_open(&pcm, "default", SND_PCM_STREAM_PLAYBACK, 0) < 0)
        pcm = nullptr;
    if (pcm && snd_pcm_set_params(pcm, SND_PCM_FORMAT_S16, SND_PCM_ACCESS_RW_INTERLEAVED,
                                  2, rate, 1, 60000) < 0) {
        snd_pcm_close(pcm);
        pcm = nullptr;
    }
    while (!quit) {
        uint8_t *data = nullptr;
        uint32_t length = 0;

        block.clear();
        if (dma->is_out_active()
            && dma->pull_data(BlockFrames * 4, &length, &data) == DmaPullResult::MoreData
            && data != nullptr) {
            const uint16_t *from = reinterpret_cast<const uint16_t *>(data);
            for (uint32_t i = 0; i < length / 2; i++)
                block.push_back((int16_t)READ_WORD_BE_A(&from[i]));
        }
        if (block.empty()) {
            usleep(5000);
            continue;
        }
        if (pcm) {
            snd_pcm_sframes_t n = snd_pcm_writei(pcm, block.data(), block.size() / 2);
            if (n < 0 && snd_pcm_recover(pcm, n, 1) < 0) {
                snd_pcm_close(pcm);
                pcm = nullptr;
            }
        } else {
            usleep((useconds_t)(block.size() / 2 * 1000000ULL / rate));
        }
    }
    if (pcm)
        snd_pcm_close(pcm);
}

void SoundServer::Impl::stop()
{
    quit = true;
    if (thread.joinable())
        thread.join();
    quit = false;
}

SoundServer::SoundServer() : impl(std::make_unique<Impl>())
{
    supports_types(HWCompType::SND_SERVER);
}

SoundServer::~SoundServer() { this->shutdown(); }

int SoundServer::start() { return 0; }

void SoundServer::shutdown() { impl->stop(); }

int SoundServer::open_out_stream(uint32_t sample_rate, DmaOutChannel *dma_ch)
{
    impl->stop();
    impl->dma = dma_ch;
    impl->rate = sample_rate;
    return 0;
}

int SoundServer::start_out_stream()
{
    if (impl->dma && !impl->thread.joinable())
        impl->thread = std::thread(&Impl::stream, impl.get());
    return 0;
}

void SoundServer::close_out_stream() { impl->stop(); }
