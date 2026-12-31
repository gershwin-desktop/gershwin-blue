/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The backend around MacPhoenix's ROM machine, a 68040 descended from
 * Basilisk II: the same systems, downloads and way of telling when the guest
 * is up and shutting it down, so the same code.  It has no removable drives,
 * and is given ~/Shared rather than all of "/", as MacPhoenix's file sharing
 * has none of Blue's limits.
 */

#define BACKEND_NAME @"MacPhoenix"
#define BACKEND_HAS_DRIVES NO
#define BACKEND_SHARES_ROOT NO
#define BasiliskIIBackend MacPhoenixBackend

#include "../BasiliskII/BasiliskIIBackend.m"
