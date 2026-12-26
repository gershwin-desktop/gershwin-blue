/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/* Keeps the pasteboard and the Mac's text clipboard in step, both ways.
   To be called on the main thread a few times a second. */
void BlueClipboardSync(void);
