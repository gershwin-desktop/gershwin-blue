/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* What the backend needs from client.cpp beyond BlueEmu.h. */

#ifdef __cplusplus
extern "C" {
#endif

/* Before Start: the Executor program, the folder the guest is to see, the
   disk images to mount, as paths with ':' between them, and the size of its
   screen. */
void BlueExecutorConfigure(const char *program, const char *shared,
                           const char *disks, int width, int height);
/* Asks the guest's program to quit, waits, and ends Executor. */
void BlueExecutorQuit(void);

#ifdef __cplusplus
}
#endif
