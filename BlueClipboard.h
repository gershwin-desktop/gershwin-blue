/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* Keeps the pasteboard and the Mac's clipboard in step, both ways: text, its
   styles and pictures.  To be called on the main thread a few times a
   second. */
void BlueClipboardSync(void);
