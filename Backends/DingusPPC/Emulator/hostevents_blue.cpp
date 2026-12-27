/*
 * Copyright (c) 2026 Simon Peter
 * Driver interface parts follow DingusPPC,
 * (C) 2018-26 The DingusPPC Development Team.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* Input comes from Blue, so there is nothing to ask the host for. */

#include <core/hostevents.h>

#include "blue.h"

EventManager *EventManager::event_manager;

void EventManager::set_keyboard_locale(uint32_t keyboard_id)
{
    this->kbd_locale = keyboard_id;
}

void EventManager::poll_events()
{
    BlueInputPoll(
        [this](const KeyboardEvent &e) { this->_keyboard_signal.emit(e); },
        [this](const MouseEvent &e) { this->_mouse_signal.emit(e); });
    BlueDrivesPoll();
    this->_post_signal.emit();
}

void EventManager::post_keyboard_state_events() {}
