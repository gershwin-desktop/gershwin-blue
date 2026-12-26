/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * Drives for Blue in an emulator of the Basilisk II family.  A disk named
 * "something.blueslot" is a removable drive: Blue puts a disk into it by
 * writing its description (BlueDisk.h) to that file, and the guest ejecting
 * it removes the file.
 */

#include <sys/stat.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include <string>

#include "sysdeps.h"
#include "disk_unix.h"
#include "BlueDisk.h"

struct disk_blue : disk_generic
{
  disk_blue(const char *path) : slot(path), disk(NULL), looked(0) { }
  virtual ~disk_blue() { drop(); }

  virtual bool is_fixed() { return false; }
  /* Asked as soon as the drive is made, so look first. */
  virtual bool is_read_only()
  {
    return !is_inserted() || !BlueDiskWritable(disk);
  }

  virtual loff_t size() { return disk ? BlueDiskSize(disk) : 0; }

  virtual size_t read(void *buf, loff_t offset, size_t length)
  {
    return disk ? BlueDiskRead(disk, buf, offset, length) : 0;
  }

  virtual size_t write(void *buf, loff_t offset, size_t length)
  {
    return disk ? BlueDiskWrite(disk, buf, offset, length) : 0;
  }

  /* The guest asks 60 times a second; the file is looked at twice. */
  virtual bool is_inserted()
  {
    struct timespec now;

    clock_gettime(CLOCK_MONOTONIC, &now);
    long long ms = now.tv_sec * 1000LL + now.tv_nsec / 1000000;
    if (ms - looked >= 500)
      {
        looked = ms;
        struct stat st;
        if (stat(slot.c_str(), &st) != 0)
          {
            drop();
          }
        else if (disk == NULL)
          {
            disk = BlueDiskOpen(slot.c_str());
            if (disk == NULL)
              {
                unlink(slot.c_str());
              }
          }
      }
    return disk != NULL;
  }

  virtual void eject()
  {
    drop();
    unlink(slot.c_str());
  }

private:
  void drop()
  {
    if (disk != NULL)
      {
        BlueDiskClose(disk);
        disk = NULL;
      }
  }

  std::string slot;
  BlueDisk *disk;
  long long looked;
};

disk_generic::status disk_blue_factory(const char *path, bool read_only,
                                       disk_generic **disk)
{
  const char *dot = strrchr(path, '.');

  (void)read_only;
  if (dot == NULL || strcmp(dot, ".blueslot") != 0)
    {
      return disk_generic::DISK_UNKNOWN;
    }
  *disk = new disk_blue(path);
  return disk_generic::DISK_VALID;
}
