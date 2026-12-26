/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What of the host the environment may touch.  Only files and folders, never
 * a device, a FIFO or a socket, which could hang the emulator, and nothing of
 * the kernel's file systems.  When all of "/" is shared, only the folders
 * people keep things in: the system's are neither seen nor reached.  Both
 * Blue and the emulators' extfs ask here, so they agree.
 */

#ifndef BLUE_REACH_H
#define BLUE_REACH_H

#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

/* The folders of "/" that are shown, besides the user's home wherever it is. */
static const char * const BlueReachFolders[] = {
  "/Applications", "/Developer", "/Local", "/Network", "/Users", "/Volumes",
  "/home", "/media", "/mnt", "/run/media"
};

enum { BlueReachCount = sizeof(BlueReachFolders) / sizeof(BlueReachFolders[0]) };

/* Whether "path" is "folder" or in it. */
static inline int BlueUnder(const char *path, const char *folder)
{
  size_t n = strlen(folder);

  if (strcmp(folder, "/") == 0)
    return path[0] == '/';
  return strncmp(path, folder, n) == 0 && (path[n] == 0 || path[n] == '/');
}

/* One of the folders shown in "/", NULL past the last of them. */
static inline const char *BlueReachFolder(int i)
{
  if (i < BlueReachCount)
    return BlueReachFolders[i];
  return i == BlueReachCount ? getenv("HOME") : NULL;
}

/* "path" without symbolic links; its last part need not exist yet.  0 when
   there is no telling where it leads. */
static inline int BlueRealPath(const char *path, char real[PATH_MAX])
{
  struct stat st;
  char folder[PATH_MAX], parent[PATH_MAX];
  const char *slash;

  if (realpath(path, real) != NULL)
    return 1;
  /* A link that leads nowhere could be made to lead anywhere. */
  if (lstat(path, &st) == 0)
    return 0;
  slash = strrchr(path, '/');
  if (slash == NULL || (size_t)(slash - path) >= sizeof(folder))
    return 0;
  snprintf(folder, sizeof(folder), "%.*s",
           slash == path ? 1 : (int)(slash - path), path);
  if (realpath(folder, parent) == NULL)
    return 0;
  return snprintf(real, PATH_MAX, "%s%s", strcmp(parent, "/") ? parent : "",
                  slash) < PATH_MAX;
}

/* Whether the resolved path "real" is in one of the folders shown in "/",
   or, with "above", only leads to one. */
static inline int BlueShownInRoot(const char *real, int above)
{
  for (int i = 0; i <= BlueReachCount; i++)
    {
      const char *folder = BlueReachFolder(i);
      char resolved[PATH_MAX];

      if (folder == NULL || realpath(folder, resolved) == NULL
          || strcmp(resolved, "/") == 0)
        continue;
      if (BlueUnder(real, resolved) || (above && BlueUnder(resolved, real)))
        return 1;
    }
  return 0;
}

/* Whether the environment may touch "path", which is in the shared folder
   "shared" or about to be made there. */
static inline int BlueReachable(const char *shared, const char *path)
{
  char real[PATH_MAX];
  struct stat st;
  int there;

  if (!BlueRealPath(path, real))
    return 0;
  there = stat(real, &st) == 0;
  if (there && !S_ISREG(st.st_mode) && !S_ISDIR(st.st_mode))
    return 0;
  if (BlueUnder(real, "/proc") || BlueUnder(real, "/sys")
      || BlueUnder(real, "/dev"))
    return 0;
  if (strcmp(shared, "/") != 0 || strcmp(real, "/") == 0)
    return 1;
  return BlueShownInRoot(real, there && S_ISDIR(st.st_mode));
}

#endif
