/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* See BlueNewDisk.h.  The layout of an HFS volume is the one in Inside
   Macintosh: Files, that of the partition map in Inside Macintosh: Devices. */

#include "BlueNewDisk.h"
#include "BlueMacName.h"

#include <algorithm>
#include <cerrno>
#include <cstdint>
#include <cstdlib>
#include <ctime>
#include <fcntl.h>
#include <string>
#include <unistd.h>
#include <vector>

namespace {

typedef std::vector<uint8_t> Bytes;

const uint32_t Sector = 512;
/* The partitioned disk: block 0, the map in blocks 1 to 63, 64 blocks for a
   driver, then the volume. */
const uint32_t MapBlocks = 63, DriverStart = 64, DriverBlocks = 64;
const uint32_t HFSStart = DriverStart + DriverBlocks;

void Put16(uint8_t *p, uint32_t v) { p[0] = v >> 8; p[1] = v; }
void Put32(uint8_t *p, uint32_t v) { Put16(p, v >> 16); Put16(p + 2, v); }

/* Seconds since 1904, in local time. */
uint32_t MacTime(time_t t)
{
  struct tm local;

  localtime_r(&t, &local);
  return (uint32_t)(t + local.tm_gmtoff + 2082844800LL);
}

bool PutAt(int fd, const Bytes &data, off_t where)
{
  size_t done = 0;

  while (done < data.size())
    {
      ssize_t n = pwrite(fd, data.data() + done, data.size() - done,
                         where + done);
      if (n < 0 && errno == EINTR)
        continue;
      if (n <= 0)
        {
          if (n == 0)
            errno = ENOSPC;
          return false;
        }
      done += n;
    }
  return true;
}

/* A B-tree node holding "records". */
Bytes Node(int type, int height, const std::vector<Bytes> &records,
           uint32_t next)
{
  Bytes node(Sector, 0);
  size_t at = 14;

  Put32(&node[0], next);
  node[8] = type;
  node[9] = height;
  Put16(&node[10], records.size());
  for (size_t i = 0; i < records.size(); i++)
    {
      Put16(&node[Sector - 2 * (i + 1)], at);
      std::copy(records[i].begin(), records[i].end(), node.begin() + at);
      at += records[i].size();
    }
  Put16(&node[Sector - 2 * (records.size() + 1)], at);
  return node;
}

/* The nodes of a tree file of "total" nodes that are not all zeros: the
   header, the nodes for the rest of the map, and the leaf when there are
   records.  The header node maps 2048 nodes, each map node 3936 more. */
Bytes Tree(uint32_t total, int keyLength, const std::vector<Bytes> &records)
{
  uint32_t maps = total > 2048 ? (total - 2048 + 3935) / 3936 : 0;
  uint32_t leaf = records.empty() ? 0 : 1 + maps;
  uint32_t used = 1 + maps + (leaf ? 1 : 0);
  Bytes header(106, 0), reserved(128, 0), map(256, 0);

  Put16(&header[0], leaf ? 1 : 0);              /* depth */
  Put32(&header[2], leaf);                      /* root */
  Put32(&header[6], records.size());
  Put32(&header[10], leaf);                     /* first leaf */
  Put32(&header[14], leaf);                     /* last leaf */
  Put16(&header[18], Sector);
  Put16(&header[20], keyLength);
  Put32(&header[22], total);
  Put32(&header[26], total - used);
  for (uint32_t i = 0; i < used; i++)
    map[i / 8] |= 0x80 >> (i % 8);

  Bytes tree = Node(1, 0, { header, reserved, map }, maps > 0 ? 1 : 0);
  for (uint32_t m = 0; m < maps; m++)
    {
      Bytes node = Node(2, 0, { Bytes(492, 0) }, m + 1 < maps ? m + 2 : 0);
      tree.insert(tree.end(), node.begin(), node.end());
    }
  if (leaf)
    {
      Bytes node = Node(0xff, 1, records, 0);
      tree.insert(tree.end(), node.begin(), node.end());
    }
  return tree;
}

/* A catalog record: its key, padded to an even length, then "data". */
Bytes Record(uint32_t parent, const std::string &name, const Bytes &data)
{
  size_t length = 6 + name.size();
  Bytes record((length + 2) & ~(size_t)1, 0);

  record[0] = length;
  Put32(&record[2], parent);
  record[6] = name.size();
  std::copy(name.begin(), name.end(), record.begin() + 7);
  record.insert(record.end(), data.begin(), data.end());
  return record;
}

/* Writes an empty volume of "sectors" sectors at byte "base" of "fd". */
bool Format(int fd, off_t base, uint64_t sectors, const std::string &name)
{
  /* Allocation blocks are as small as their 16 bit numbers allow. */
  uint32_t blockSize = (sectors / 65536 + 1) * Sector;
  uint32_t per = blockSize / Sector;
  /* Before the blocks: boot blocks, the master directory block and the
     bitmap.  After them: its copy and a spare sector.  The bitmap has room
     for a block for every part of the whole volume, as fsck wants. */
  uint32_t bitmapSectors = (sectors / per + 4095) / 4096;
  uint32_t firstBlock = 3 + bitmapSectors;
  uint32_t blocks = (sectors - firstBlock - 2) / per;

  /* Each tree gets 1/128 of the volume, at least 6 KB; both grow later. */
  uint64_t room = (uint64_t)blocks * blockSize / 128;
  auto treeBlocks = [&](uint64_t max) {
    uint64_t bytes = std::max<uint64_t>(std::min(room, max), 6144);
    return (uint32_t)((bytes + blockSize - 1) / blockSize);
  };
  uint32_t extents = treeBlocks(1 << 20), catalog = treeBlocks(4 << 20);
  uint32_t used = extents + catalog;
  uint32_t now = MacTime(time(NULL));

  Bytes folder(70, 0), thread(46, 0);
  folder[0] = 1;
  Put32(&folder[6], 2);                         /* the root's number */
  Put32(&folder[10], now);
  Put32(&folder[14], now);
  thread[0] = 3;
  Put32(&thread[10], 1);
  thread[14] = name.size();
  std::copy(name.begin(), name.end(), thread.begin() + 15);

  Bytes bitmap(bitmapSectors * Sector, 0);
  for (uint32_t i = 0; i < used; i++)
    bitmap[i / 8] |= 0x80 >> (i % 8);

  Bytes mdb(Sector, 0);
  mdb[0] = 'B';
  mdb[1] = 'D';
  Put32(&mdb[2], now);
  Put32(&mdb[6], now);
  Put16(&mdb[10], 0x0100);                      /* unmounted properly */
  Put16(&mdb[14], 3);                           /* where the bitmap is */
  Put16(&mdb[18], blocks);
  Put32(&mdb[20], blockSize);
  Put32(&mdb[24], blockSize * 4);               /* clump */
  Put16(&mdb[28], firstBlock);
  Put32(&mdb[30], 16);                          /* next file number */
  Put16(&mdb[34], blocks - used);
  mdb[36] = name.size();
  std::copy(name.begin(), name.end(), mdb.begin() + 37);
  Put32(&mdb[74], extents * blockSize);
  Put32(&mdb[78], catalog * blockSize);
  Put32(&mdb[130], extents * blockSize);
  Put16(&mdb[134], 0);
  Put16(&mdb[136], extents);
  Put32(&mdb[146], catalog * blockSize);
  Put16(&mdb[150], extents);
  Put16(&mdb[152], catalog);

  off_t first = base + (off_t)firstBlock * Sector;
  return PutAt(fd, mdb, base + 2 * Sector)
    && PutAt(fd, mdb, base + (off_t)(sectors - 2) * Sector)
    && PutAt(fd, bitmap, base + 3 * Sector)
    && PutAt(fd, Tree(extents * per, 7, {}), first)
    && PutAt(fd, Tree(catalog * per, 37,
                      { Record(1, name, folder), Record(2, "", thread) }),
             first + (off_t)extents * blockSize);
}

/* Block 0 and the partition map of a disk of "sectors" sectors. */
bool Partition(int fd, uint32_t sectors)
{
  static const struct
  {
    const char *name, *type;
    uint32_t start, count, status;
  } Entries[] = {
    { "Apple", "Apple_partition_map", 1, MapBlocks, 0x03 },
    /* No driver in it yet, so not valid to the ROM. */
    { "Macintosh", "Apple_Driver43", DriverStart, DriverBlocks, 0 },
    { "MacOS", "Apple_HFS", HFSStart, 0, 0x37 },
  };
  const uint32_t count = sizeof(Entries) / sizeof(Entries[0]);
  Bytes start(Sector * (1 + count), 0);

  start[0] = 'E';
  start[1] = 'R';
  Put16(&start[2], Sector);
  Put32(&start[4], sectors);
  Put16(&start[8], 1);                          /* device type and number */
  Put16(&start[10], 1);
  for (uint32_t i = 0; i < count; i++)
    {
      uint8_t *p = &start[Sector * (1 + i)];
      uint32_t size = Entries[i].count ? Entries[i].count
                                       : sectors - Entries[i].start;

      p[0] = 'P';
      p[1] = 'M';
      Put32(p + 4, count);
      Put32(p + 8, Entries[i].start);
      Put32(p + 12, size);
      strncpy((char *)p + 16, Entries[i].name, 31);
      strncpy((char *)p + 48, Entries[i].type, 31);
      Put32(p + 84, size);                      /* data blocks */
      Put32(p + 88, Entries[i].status);
    }
  return PutAt(fd, start, 0);
}

int Fail(char *error, size_t length, const char *why, const char *more = NULL)
{
  if (error != NULL && length > 0)
    snprintf(error, length, "%s%s%s", why, more ? ": " : "", more ? more : "");
  return 0;
}

} // namespace

int BlueNewDiskCreate(const char *path, BlueNewKind kind, long long bytes,
                      const char *macName, char *error, size_t errorLength)
{
  if (error != NULL && errorLength > 0)
    error[0] = 0;
  if (path == NULL || path[0] == 0)
    return Fail(error, errorLength, "No file name was given");
  size_t n = macName != NULL ? strlen(macName) : 0;
  if (n == 0)
    return Fail(error, errorLength, "The disk needs a name");
  if (n > 27)
    return Fail(error, errorLength,
                "The name of a disk can have at most 27 characters");
  for (size_t i = 0; i < n; i++)
    if (macName[i] == ':' || (unsigned char)macName[i] < 32
        || macName[i] == 127)
      return Fail(error, errorLength,
                  "The name of a disk cannot contain a colon or a control "
                  "character");

  switch (kind)
    {
    case BlueNewFloppy800:
      bytes = 800 * 1024;
      break;
    case BlueNewFloppy1440:
      bytes = 1440 * 1024;
      break;
    case BlueNewVolume:
      if (bytes < BlueNewDiskMinVolume)
        return Fail(error, errorLength, "A disk needs at least 800 KB");
      break;
    case BlueNewSCSI:
      if (bytes < BlueNewDiskMinSCSI)
        return Fail(error, errorLength, "A SCSI disk needs at least 2 MB");
      break;
    default:
      return Fail(error, errorLength, "Unknown kind of disk");
    }
  if (bytes > BlueNewDiskMax)
    return Fail(error, errorLength, "A disk can have at most 2 GB");
  uint64_t sectors = bytes / Sector;

  int fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0666);
  if (fd < 0)
    return Fail(error, errorLength,
                errno == EEXIST ? "There is already a file with that name"
                                : "The file could not be made",
                errno == EEXIST ? NULL : strerror(errno));
  bool ok = ftruncate(fd, sectors * Sector) == 0;
  if (ok && kind == BlueNewSCSI)
    ok = Partition(fd, sectors)
      && Format(fd, (off_t)HFSStart * Sector, sectors - HFSStart, macName);
  else if (ok)
    ok = Format(fd, 0, sectors, macName);
  ok = ok && fsync(fd) == 0;
  int why = errno;
  if (close(fd) != 0 && ok)
    {
      why = errno;
      ok = false;
    }
  if (!ok)
    {
      unlink(path);
      return Fail(error, errorLength, "The disk could not be written",
                  strerror(why));
    }
  return 1;
}

const char *BlueNewDiskSuggestedName(BlueNewKind kind, const char *macName)
{
  static std::string result;
  const char *prefix = kind == BlueNewSCSI ? "HD10_512 " : "";
  const char *extension = kind == BlueNewSCSI ? ".hda" : ".dsk";
  /* BlueSCSI reads names of up to 64 characters. */
  size_t room = 63 - strlen(prefix) - strlen(extension);
  std::string name;

  for (const char *s = macName != NULL ? macName : ""; *s != 0; s++)
    {
      unsigned c = (unsigned char)*s;
      std::string utf8;

      if (c >= 128)
        c = BlueMacRoman[c - 128];
      /* Apple's logo is in a private part of Unicode. */
      if (c < 32 || c == 127 || c == 0xf8ff || (c < 128 && strchr("/\\:*?\"<>|", c)))
        c = '-';
      if (c < 0x80)
        utf8 += c;
      else if (c < 0x800)
        {
          utf8 += 0xc0 | (c >> 6);
          utf8 += 0x80 | (c & 0x3f);
        }
      else
        {
          utf8 += 0xe0 | (c >> 12);
          utf8 += 0x80 | ((c >> 6) & 0x3f);
          utf8 += 0x80 | (c & 0x3f);
        }
      if (name.size() + utf8.size() > room)
        break;
      name += utf8;
    }
  /* A leading dot would hide the file, and adapters skip those. */
  while (!name.empty() && (name[0] == '.' || name[0] == ' '))
    name.erase(0, 1);
  if (name.empty())
    name = "Disk";
  result = prefix + name + extension;
  return result.c_str();
}
