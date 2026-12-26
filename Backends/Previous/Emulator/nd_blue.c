/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * The NeXTdimension board is left out (see the patch); these are the calls
 * the rest of Previous makes about it.
 */

#include "main.h"
#include "dimension.hpp"

static void Run(int cycles) { (void)cycles; }
i860_run_func i860_Run = Run;

void ND_VBL_Handler(void) {}
void ND_Video_VBL_Handler(void) {}
void nd_start_interrupts(void) {}
void nd_display_repaint(void) {}
bool nd_video_enabled(int slot) { (void)slot; return false; }
uint32_t *nd_vram_for_slot(int slot) { (void)slot; return NULL; }
void nd_start_debugger(void) {}
const char *nd_reports(uint64_t realTime, uint64_t hostTime)
{
  (void)realTime; (void)hostTime;
  return "";
}
