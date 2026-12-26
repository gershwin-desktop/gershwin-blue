/*
 * Copyright (c) 2026 Simon Peter
 * Driver interface parts follow DingusPPC,
 * (C) 2018-26 The DingusPPC Development Team.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* DingusPPC's display for Blue: no window of its own.  Each frame, with the
   guest's pointer drawn into it, is handed to Blue. */

#include <devices/video/display.h>

#include <cstring>
#include <vector>

#include "blue.h"

/* A setting of the SDL display that the machines read. */
bool g_auto_grab_mouse = false;

class Display::Impl {
public:
    int width = 0, height = 0;
    std::vector<uint32_t> screen;       /* as the guest drew it */
    std::vector<uint32_t> shown;        /* with the pointer */
    std::vector<uint32_t> cursor;
    int cursorWidth = 0, cursorHeight = 0;
};

Display::Display() : impl(std::make_unique<Impl>()) {}
Display::~Display() {}

bool Display::configure(int width, int height)
{
    bool first = impl->width == 0;

    impl->width = width;
    impl->height = height;
    impl->screen.assign((size_t)width * height, 0xff000000);
    return first;
}

void Display::blank()
{
    impl->screen.assign(impl->screen.size(), 0xff000000);
    if (!impl->screen.empty())
        BlueFramePublish(impl->screen.data(), impl->width, impl->height);
}

void Display::update(std::function<void(uint8_t *dst_buf, int dst_pitch)> convert_fb_cb,
                     std::function<void(uint8_t *dst_buf, int dst_pitch)> cursor_ovl_cb,
                     bool draw_hw_cursor, int cursor_x, int cursor_y, bool)
{
    uint8_t *to = reinterpret_cast<uint8_t *>(impl->screen.data());

    convert_fb_cb(to, impl->width * 4);
    if (cursor_ovl_cb != nullptr)
        cursor_ovl_cb(to, impl->width * 4);
    impl->shown = impl->screen;
    if (draw_hw_cursor) {
        for (int y = 0; y < impl->cursorHeight; y++) {
            for (int x = 0; x < impl->cursorWidth; x++) {
                const int sx = cursor_x + x, sy = cursor_y + y;
                const uint32_t c = impl->cursor[(size_t)y * impl->cursorWidth + x];
                const unsigned a = c >> 24;

                if (!a || sx < 0 || sy < 0 || sx >= impl->width || sy >= impl->height)
                    continue;
                uint32_t &p = impl->shown[(size_t)sy * impl->width + sx];
                const uint32_t rb = ((c & 0xff00ff) * a + (p & 0xff00ff) * (255 - a)) / 255;
                const uint32_t g = ((c & 0x00ff00) * a + (p & 0x00ff00) * (255 - a)) / 255;
                p = 0xff000000 | (rb & 0xff00ff) | (g & 0x00ff00);
            }
        }
    }
    for (uint32_t &p : impl->shown)
        p |= 0xff000000;
    BlueFramePublish(impl->shown.data(), impl->width, impl->height);
}

void Display::update_skipped() {}

void Display::setup_hw_cursor(std::function<void(uint8_t *dst_buf, int dst_pitch)> draw_hw_cursor,
                              int cursor_width, int cursor_height)
{
    impl->cursorWidth = cursor_width;
    impl->cursorHeight = cursor_height;
    impl->cursor.assign((size_t)cursor_width * cursor_height, 0);
    draw_hw_cursor(reinterpret_cast<uint8_t *>(impl->cursor.data()), cursor_width * 4);
}

/* There is no window to size, title or grab the mouse in. */
void Display::configure_dest() {}
void Display::configure_texture() {}
void Display::update_window_size() {}
void Display::handle_events(const WindowEvent &) {}
void Display::update_window_title() {}
void Display::toggle_mouse_grab() {}
void Display::update_mouse_grab(bool) {}
