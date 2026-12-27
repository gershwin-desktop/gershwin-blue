/*
 * Copyright (c) 2026 Simon Peter
 * Driver interface parts follow DingusPPC,
 * (C) 2018-26 The DingusPPC Development Team.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* DingusPPC's display for Blue: no window of its own.  Each frame, and the
   guest's pointer, are handed to Blue. */

#include <devices/video/display.h>

#include <cstring>
#include <vector>

#include "blue.h"

/* A setting of the SDL display that the machines read. */
bool g_auto_grab_mouse = false;

class Display::Impl {
public:
    int width = 0, height = 0;
    std::vector<uint32_t> screen;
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
    /* The guest's pointer is the host's (BlueCursorPublish), so it is not
       drawn into the picture, where it would stick to a window. */
    (void)draw_hw_cursor;
    (void)cursor_x;
    (void)cursor_y;
    for (uint32_t &p : impl->screen)
        p |= 0xff000000;
    BlueFramePublish(impl->screen.data(), impl->width, impl->height);
}

void Display::update_skipped() {}

void Display::setup_hw_cursor(std::function<void(uint8_t *dst_buf, int dst_pitch)> draw_hw_cursor,
                              int cursor_width, int cursor_height)
{
    impl->cursorWidth = cursor_width;
    impl->cursorHeight = cursor_height;
    impl->cursor.assign((size_t)cursor_width * cursor_height, 0);
    draw_hw_cursor(reinterpret_cast<uint8_t *>(impl->cursor.data()), cursor_width * 4);
    BlueCursorPublish(impl->cursor.data(), cursor_width, cursor_height);
}

/* There is no window to size, title or grab the mouse in. */
void Display::configure_dest() {}
void Display::configure_texture() {}
void Display::update_window_size() {}
void Display::handle_events(const WindowEvent &) {}
void Display::update_window_title() {}
void Display::toggle_mouse_grab() {}
void Display::update_mouse_grab(bool) {}
