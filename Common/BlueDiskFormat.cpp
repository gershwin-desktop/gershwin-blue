/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The emulators' disk driver gets the whole disk: in a partitioned one it
 * mounts the first "Apple_HFS" partition, else the disk as one volume.
 */

#include "BlueDiskFormat.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>
#ifdef BLUE_WITH_BZIP2
#include <bzlib.h>
#endif

#include <algorithm>
#include <functional>
#include <string>
#include <vector>

/* How much of the start of a disk tells what it is. */
static const size_t HeadSize = 0xa000;
/* No disk of these guests comes near this; a file claiming more is not one. */
static const long long Largest = 64LL << 30;

static const uint8_t Sync[12] = { 0, 255, 255, 255, 255, 255,
                                  255, 255, 255, 255, 255, 0 };

static unsigned Be16(const uint8_t *p) { return (p[0] << 8) | p[1]; }
static uint32_t Be32(const uint8_t *p)
{
  return ((uint32_t)Be16(p) << 16) | Be16(p + 2);
}
static uint64_t Be64(const uint8_t *p)
{
  return ((uint64_t)Be32(p) << 32) | Be32(p + 4);
}
static unsigned Le16(const uint8_t *p) { return p[0] | (p[1] << 8); }
static uint32_t Le32(const uint8_t *p)
{
  return Le16(p) | ((uint32_t)Le16(p + 2) << 16);
}
static uint64_t Le64(const uint8_t *p)
{
  return Le32(p) | ((uint64_t)Le32(p + 4) << 32);
}

/* A regular file, read by position. */
struct File
{
  int fd;
  long long size;

  File() : fd(-1), size(0) { }
  ~File() { if (fd >= 0) close(fd); }

  bool Open(const char *path)
  {
    struct stat st;

    fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0 || fstat(fd, &st) != 0 || !S_ISREG(st.st_mode))
      {
        return false;
      }
    size = st.st_size;
    return true;
  }

  size_t Read(void *to, long long offset, size_t length) const
  {
    size_t done = 0;

    while (done < length && offset >= 0 && offset < size)
      {
        ssize_t n = pread(fd, (char *)to + done, length - done, offset + done);

        if (n < 0 && errno == EINTR)
          {
            continue;
          }
        if (n <= 0)
          {
            break;
          }
        done += n;
      }
    return done;
  }

  bool All(void *to, long long offset, size_t length) const
  {
    return Read(to, offset, length) == length;
  }

  std::vector<uint8_t> Start(long long offset, long long length) const
  {
    std::vector<uint8_t> bytes((size_t)std::max(0LL,
      std::min(length, (long long)HeadSize)));

    bytes.resize(bytes.empty() ? 0 : Read(bytes.data(), offset, bytes.size()));
    return bytes;
  }
};

static void Say(BlueImageInfo *info, const std::string &what)
{
  snprintf(info->what, sizeof(info->what), "%s", what.c_str());
}

static int No(BlueImageInfo *info, const char *why)
{
  memset(info, 0, sizeof(*info));
  Say(info, why);
  return 0;
}

static const char *FloppyName(long long size)
{
  switch (size)
    {
      case 368640: return "360K floppy";
      case 409600: return "400K floppy";
      case 737280: return "720K floppy";
      case 819200: return "800K floppy";
      case 1474560: return "1.4 MB floppy";
      case 2949120: return "2.8 MB floppy";
    }
  return NULL;
}

/* The content of a disk, from its first bytes.  "size" is its length, or -1
   when a packed stream does not tell. */
static int Volume(const uint8_t *p, size_t n, long long size,
                  BlueImageInfo *info)
{
  memset(info, 0, sizeof(*info));
  if (n < 2048)
    {
      return 0;
    }

  bool iso = n >= 0x8800
    && ((memcmp(p + 0x8001, "CD001", 5) == 0 && p[0x8000] <= 3
         && p[0x8006] == 1)
        /* High Sierra, the form before ISO 9660. */
        || memcmp(p + 0x8009, "CDROM", 5) == 0);
  bool dvd = size > (900LL << 20);
  const char *disc = dvd ? "DVD" : "CD";

  if (memcmp(p + 512, "EFI PART", 8) == 0)
    {
      return No(info, "GUID-partitioned disk: too new for this system");
    }
  if (memcmp(p + 32, "NXSB", 4) == 0)
    {
      return No(info, "APFS volume: too new for this system");
    }

  /* An Apple partition map. */
  unsigned blockSize = Be16(p + 2);
  bool map = p[512] == 'P' && p[513] == 'M';
  if (!map && p[0] == 'E' && p[1] == 'R' && blockSize == 2048 && n >= 2050)
    {
      map = p[2048] == 'P' && p[2049] == 'M';
    }
  if (map)
    {
      bool mac = false, newer = false, cut = false;

      /* The driver looks at the first 64 blocks. */
      for (size_t at = 512; at < 64 * 512 && at + 512 <= n; at += 512)
        {
          if (p[at] != 'P' || p[at + 1] != 'M')
            {
              continue;
            }
          if (memcmp(p + at + 48, "Apple_HFS", 10) == 0)
            {
              long long start = (long long)Be32(p + at + 8) * 512;
              long long end = start + (long long)Be32(p + at + 12) * 512;

              mac = true;
              cut = size >= 0 && end > size && !iso;
              break;
            }
          if (memcmp(p + at + 48, "Apple_HFSX", 11) == 0)
            {
              newer = true;
            }
        }
      if (!mac && newer && !iso)
        {
          return No(info, "HFSX volume: too new for this system");
        }
      info->cd = iso;
      /* A disk without a Mac volume would only be offered to be erased. */
      info->writable = mac && !iso && !cut;
      Say(info, iso ? std::string(disc) + " (Mac and PC)"
          : !mac ? "Partitioned disk without a Mac volume"
          : cut ? "Hard disk (cut short)" : "Hard disk");
      return 1;
    }

  const uint8_t *m = p + 1024;
  bool hfs = m[0] == 'B' && m[1] == 'D';
  bool plus = m[0] == 'H' && m[1] == '+' && Be16(m + 2) == 4;
  bool mfs = m[0] == 0xd2 && m[1] == 0xd7;
  long long volume = 0;

  if (hfs || mfs)
    {
      uint32_t block = Be32(m + 20);

      if (block == 0 || block % 512 != 0 || Be16(m + 18) == 0)
        {
          hfs = mfs = false;
        }
      else
        {
          volume = (long long)Be16(m + 28) * 512
            + (long long)Be16(m + 18) * block;
        }
    }
  if (plus)
    {
      uint32_t block = Be32(m + 40);

      if (block < 512 || (block & (block - 1)) != 0 || Be32(m + 44) == 0)
        {
          plus = false;
        }
      else
        {
          volume = (long long)Be32(m + 44) * block;
        }
    }
  if (m[0] == 'H' && m[1] == 'X' && Be16(m + 2) == 5 && !iso)
    {
      return No(info, "HFSX volume: too new for this system");
    }
  if (hfs || plus || mfs)
    {
      bool cut = size >= 0 && volume > size && !iso;
      const char *floppy = FloppyName(size);
      std::string what = iso ? std::string(disc) + " (Mac and PC)"
        : floppy != NULL ? floppy : "Hard disk";

      info->cd = iso;
      info->mfs = mfs;
      info->writable = !iso && !cut;
      Say(info, cut ? what + " (cut short)" : what);
      return 1;
    }

  if (iso)
    {
      info->cd = 1;
      Say(info, disc);
      return 1;
    }
  for (size_t at = 0x8001; at + 4 <= n; at += 2048)
    {
      if (memcmp(p + at, "NSR0", 4) == 0)
        {
          return No(info, "UDF-only disc: not readable by this system");
        }
    }

  /* A PC disk: only floppies are known to mount. */
  if ((p[0] == 0xeb || p[0] == 0xe9) && p[510] == 0x55 && p[511] == 0xaa
      && Le16(p + 11) == 512 && p[13] != 0 && (p[13] & (p[13] - 1)) == 0
      && Le16(p + 14) != 0 && (p[16] == 1 || p[16] == 2) && p[21] >= 0xf0)
    {
      long long total = Le16(p + 19) ? Le16(p + 19) : Le32(p + 32);

      if (size > 2880 * 1024 || total > 5760)
        {
          return No(info, "PC hard disk: only PC floppies can be used");
        }
      bool cut = size >= 0 && total * 512 > size;
      const char *floppy = FloppyName(size >= 0 ? size : total * 512);
      std::string what = std::string("PC ") + (floppy ? floppy : "floppy");

      info->writable = !cut;
      Say(info, cut ? what + " (cut short)" : what);
      return 1;
    }
  return 0;
}

static int DiskCopy(const uint8_t *p, size_t n, long long size,
                    BlueImageInfo *info)
{
  if (n < 84 || p[0] > 63 || p[82] != 1 || p[83] != 0)
    {
      return 0;
    }
  long long data = Be32(p + 64), tags = Be32(p + 68);
  if (data <= 0 || data % 512 != 0 || tags % 12 != 0
      || (size >= 0 && 84 + data + tags != size))
    {
      return 0;
    }
  const char *floppy = FloppyName(data);

  memset(info, 0, sizeof(*info));
  info->offset = 84;
  info->length = data;
  info->mfs = n >= 84 + 1026 && p[84 + 1024] == 0xd2 && p[84 + 1025] == 0xd7;
  /* Not written: its header keeps a checksum of the disk. */
  Say(info, std::string(floppy ? floppy : "Disk") + " (Disk Copy 4.2)");
  return 1;
}

static int RawCD(const uint8_t *p, size_t n, long long size,
                 BlueImageInfo *info)
{
  memset(info, 0, sizeof(*info));
  if (n < 16 || memcmp(p, Sync, sizeof(Sync)) != 0
      || (p[15] != 1 && p[15] != 2))
    {
      return 0;
    }
  if (size >= 0 && size % 2352 != 0)
    {
      return No(info, "Raw CD image that is cut short");
    }
  info->cd = 1;
  Say(info, "CD");
  if (p[15] == 2)
    {
      /* The data is elsewhere in the sector than BlueDisk picks it from. */
      return 2;
    }
  info->sector = 2352;
  return 1;
}

static uint16_t Crc16(const uint8_t *p, size_t n)
{
  uint16_t crc = 0;

  while (n-- > 0)
    {
      crc ^= *p++ << 8;
      for (int i = 0; i < 8; i++)
        {
          crc = crc & 0x8000 ? (crc << 1) ^ 0x1021 : crc << 1;
        }
    }
  return crc;
}

/* The length of the data fork when "p" starts a MacBinary file, else 0. */
static long long MacBinary(const uint8_t *p, size_t n, long long size)
{
  if (n < 128 || p[0] != 0 || p[1] < 1 || p[1] > 63 || p[74] != 0
      || p[82] != 0)
    {
      return 0;
    }
  long long data = Be32(p + 83), resource = Be32(p + 87);
  bool first = true;

  for (int i = 99; i < 128; i++)
    {
      first = first && p[i] == 0;
    }
  if ((!first && Crc16(p, 124) != Be16(p + 124)) || data == 0
      || data > 0x7fffffff || resource > 0x7fffffff)
    {
      return 0;
    }
  if (size >= 0
      && 128 + (resource ? (data + 127) / 128 * 128 + resource : data) > size)
    {
      return 0;
    }
  return data;
}

/* What a plain or wrapped image is, from its first bytes: 1 or 2 as
   BlueImageProbe answers, 0 with or without a reason. */
static int Plain(const std::vector<uint8_t> &head, long long size,
                 BlueImageInfo *info)
{
  const uint8_t *p = head.data();
  size_t n = head.size();
  int found;

  memset(info, 0, sizeof(*info));
  if (n > 262 && memcmp(p + 257, "ustar", 5) == 0)
    {
      return 0;
    }
  if ((found = RawCD(p, n, size, info)) != 0 || info->what[0] != 0)
    {
      return found;
    }
  if (DiskCopy(p, n, size, info))
    {
      return 1;
    }

  long long data = MacBinary(p, n, size);
  if (data != 0)
    {
      std::vector<uint8_t> in(head.begin() + 128,
                              head.begin() + std::min((long long)n,
                                                      128 + data));

      if (DiskCopy(in.data(), in.size(), data, info))
        {
          info->offset += 128;
          return 1;
        }
      if (Volume(in.data(), in.size(), data, info))
        {
          info->offset = 128;
          info->length = data;
          return 1;
        }
      if (n >= 128 && memcmp(p + 69, "ddsk", 4) == 0)
        {
          return No(info, "Packed Disk Copy image: open it with Disk Copy");
        }
      return 0;
    }
  return Volume(p, n, size, info);
}

/* Output that leaves holes where there are only zeros. */
struct Out
{
  int fd;
  std::string temporary;
  std::string error;

  Out() : fd(-1) { }
  ~Out()
  {
    if (fd >= 0)
      {
        close(fd);
      }
    if (!temporary.empty())
      {
        unlink(temporary.c_str());
      }
  }

  bool Open(const char *path)
  {
    std::string name = std::string(path) + ".XXXXXX";

    fd = mkstemp(&name[0]);
    if (fd < 0)
      {
        error = std::string("Cannot write there: ") + strerror(errno);
        return false;
      }
    temporary = name;
    fchmod(fd, 0644);
    return true;
  }

  bool Write(const uint8_t *from, size_t length, long long at)
  {
    while (length > 0)
      {
        size_t n = std::min(length, (size_t)4096), i = 0;

        while (i < n && from[i] == 0)
          {
            i++;
          }
        if (i < n)
          {
            for (size_t done = 0; done < n; )
              {
                ssize_t w = pwrite(fd, from + done, n - done, at + done);

                if (w <= 0)
                  {
                    if (w < 0 && errno == EINTR)
                      {
                        continue;
                      }
                    error = std::string("Cannot write: ")
                      + strerror(w < 0 ? errno : ENOSPC);
                    return false;
                  }
                done += w;
              }
          }
        from += n;
        at += n;
        length -= n;
      }
    return true;
  }

  bool Finish(const char *path, long long size)
  {
    if (ftruncate(fd, size) != 0 || fsync(fd) != 0
        || rename(temporary.c_str(), path) != 0)
      {
        error = std::string("Cannot write: ") + strerror(errno);
        return false;
      }
    temporary.clear();
    return true;
  }
};

typedef std::function<bool(const uint8_t *, size_t)> Sink;

/* Inflates the file's bytes from "offset" on: a zlib stream (window 15), a
   raw one (-15) or gzip with all its members (31).  Stops when "sink" says so,
   and then answers true.  false for data that is damaged or ends early. */
static bool Inflate(const File &file, long long offset, long long length,
                    int window, const Sink &sink)
{
  std::vector<uint8_t> in(65536), out(65536);
  z_stream z;
  bool done = false, good = false;

  memset(&z, 0, sizeof(z));
  if (inflateInit2(&z, window) != Z_OK)
    {
      return false;
    }
  while (!done)
    {
      if (z.avail_in == 0)
        {
          size_t n = (size_t)std::max(0LL,
            std::min(length, (long long)in.size()));

          n = n ? file.Read(in.data(), offset, n) : 0;
          offset += n;
          length -= n;
          z.next_in = in.data();
          z.avail_in = n;
        }
      z.next_out = out.data();
      z.avail_out = out.size();
      int result = inflate(&z, Z_NO_FLUSH);
      size_t n = out.size() - z.avail_out;

      if (n > 0 && !sink(out.data(), n))
        {
          good = true;
          break;
        }
      if (result == Z_STREAM_END)
        {
          good = done = true;
          if (window == 31)
            {
              /* Another member may follow; anything else is padding. */
              long long next = offset - z.avail_in;
              uint8_t magic[2];

              if (file.All(magic, next, 2) && magic[0] == 0x1f
                  && magic[1] == 0x8b && inflateReset(&z) == Z_OK)
                {
                  length += z.avail_in;
                  offset = next;
                  z.avail_in = 0;
                  good = done = false;
                }
            }
        }
      else if (result != Z_OK || (n == 0 && z.avail_in == 0 && length <= 0))
        {
          done = true;
        }
    }
  inflateEnd(&z);
  return good;
}

/* Zip: the one disk image in it. */

struct Entry
{
  unsigned method, flags;
  uint32_t crc;
  long long packed, size, data;
};

static bool Directory(const File &file, long long *at, long long *length)
{
  size_t n = (size_t)std::min(file.size, 65557LL);
  std::vector<uint8_t> tail(n);

  if (n < 22 || !file.All(tail.data(), file.size - n, n))
    {
      return false;
    }
  for (long long i = n - 22; i >= 0; i--)
    {
      const uint8_t *e = &tail[i];

      if (Le32(e) != 0x06054b50)
        {
          continue;
        }
      *length = Le32(e + 12);
      *at = Le32(e + 16);
      uint8_t locator[20], wide[56];
      if (file.All(locator, file.size - n + i - 20, 20)
          && Le32(locator) == 0x07064b50
          && file.All(wide, Le64(locator + 8), 56)
          && Le32(wide) == 0x06064b50)
        {
          *length = Le64(wide + 40);
          *at = Le64(wide + 48);
        }
      return *at >= 0 && *length >= 0 && *length <= (16 << 20)
        && *at <= file.size - *length;
    }
  return false;
}

/* The start of an entry's contents. */
static std::vector<uint8_t> EntryStart(const File &file, const Entry &e)
{
  if (e.method == 0)
    {
      return file.Start(e.data, e.size);
    }

  std::vector<uint8_t> head;
  Inflate(file, e.data, e.packed, -15, [&](const uint8_t *p, size_t n) {
    head.insert(head.end(), p, p + std::min(n, HeadSize - head.size()));
    return head.size() < HeadSize;
  });
  return head;
}

/* 2 with "found" when the archive holds one image; else 0 with or without a
   reason. */
static int Zip(const File &file, Entry *found, BlueImageInfo *info)
{
  long long at, length;
  const char *why = "";
  int images = 0;

  memset(info, 0, sizeof(*info));
  if (!Directory(file, &at, &length))
    {
      return 0;
    }
  std::vector<uint8_t> list((size_t)length);
  if (!file.All(list.data(), at, list.size()))
    {
      return 0;
    }
  for (size_t i = 0, seen = 0; i + 46 <= list.size() && seen < 256; )
    {
      const uint8_t *c = &list[i];

      if (Le32(c) != 0x02014b50)
        {
          break;
        }
      size_t name = Le16(c + 28), extra = Le16(c + 30), note = Le16(c + 32);
      if (i + 46 + name + extra + note > list.size())
        {
          break;
        }
      i += 46 + name + extra + note;

      std::string path((const char *)c + 46, name);
      size_t slash = path.rfind('/');
      std::string leaf = slash == std::string::npos ? path
        : path.substr(slash + 1);
      /* What a Mac adds to its archives is not counted. */
      if (leaf.empty() || leaf[0] == '.' || path.compare(0, 9, "__MACOSX/") == 0)
        {
          continue;
        }
      seen++;

      Entry e;
      e.flags = Le16(c + 8);
      e.method = Le16(c + 10);
      e.crc = Le32(c + 16);
      e.packed = Le32(c + 20);
      e.size = Le32(c + 24);
      long long local = Le32(c + 42);

      /* The larger numbers, for those that do not fit. */
      const uint8_t *x = c + 46 + name, *end = x + extra;
      while (end - x >= 4)
        {
          unsigned id = Le16(x), count = Le16(x + 2);
          const uint8_t *v = x + 4;

          if (count > end - v)
            {
              break;
            }
          x = v + count;
          if (id != 1)
            {
              continue;
            }
          long long *fields[3] = { &e.size, &e.packed, &local };
          for (int f = 0; f < 3; f++)
            {
              if (*fields[f] == 0xffffffffLL && x - v >= 8)
                {
                  *fields[f] = Le64(v);
                  v += 8;
                }
            }
        }

      if (e.flags & 1)
        {
          why = "Password-protected archive";
          continue;
        }
      if (e.method != 0 && e.method != 8)
        {
          why = "Archive packed in a way Blue cannot unpack";
          continue;
        }
      uint8_t h[30];
      if (local < 0 || !file.All(h, local, 30) || Le32(h) != 0x04034b50)
        {
          continue;
        }
      e.data = local + 30 + Le16(h + 26) + Le16(h + 28);
      if (e.size < 2048 || e.size > Largest || e.packed < 0
          || e.data > file.size || e.packed > file.size - e.data
          || (e.method == 0 && e.packed != e.size))
        {
          continue;
        }

      BlueImageInfo in;
      if (Plain(EntryStart(file, e), e.size, &in) != 0)
        {
          images++;
          *found = e;
          *info = in;
        }
    }
  if (images == 1)
    {
      return 2;
    }
  return No(info, images > 1 ? "Archive holds several disk images" : why);
}

/* UDIF (.dmg): compressed runs of sectors, listed in a property list, found
   through a trailer. */

struct Run
{
  uint32_t type;
  long long sector, count, offset, length;
};

static bool Base64(const char *from, const char *end,
                   std::vector<uint8_t> *to)
{
  uint32_t bits = 0;
  int count = 0;

  for (; from < end; from++)
    {
      char c = *from;
      int v = c >= 'A' && c <= 'Z' ? c - 'A' : c >= 'a' && c <= 'z' ? c - 'a' + 26
        : c >= '0' && c <= '9' ? c - '0' + 52 : c == '+' ? 62 : c == '/' ? 63 : -1;

      if (v >= 0)
        {
          bits = (bits << 6) | v;
          count += 6;
          if (count >= 8)
            {
              count -= 8;
              to->push_back((bits >> count) & 0xff);
            }
        }
      else if (c == '=')
        {
          break;
        }
      else if (strchr(" \t\r\n", c) == NULL || c == 0)
        {
          return false;
        }
    }
  return true;
}

/* 0 when "file" has no UDIF trailer; 2 with the runs; -1 with a reason. */
static int Udif(const File &file, std::vector<Run> *runs, long long *sectors,
                const char **why)
{
  uint8_t k[512];

  if (file.size < 512 || !file.All(k, file.size - 512, 512)
      || memcmp(k, "koly", 4) != 0 || Be32(k + 4) != 4 || Be32(k + 8) != 512)
    {
      return 0;
    }
  uint64_t fork = Be64(k + 0x18), xml = Be64(k + 0xd8), xmlLength = Be64(k + 0xe0);
  *sectors = Be64(k + 0x1ec);
  *why = "Damaged .dmg image";
  if (*sectors <= 0 || *sectors > Largest / 512 || fork > (uint64_t)file.size)
    {
      return -1;
    }
  if (xmlLength == 0)
    {
      *why = ".dmg of an early kind, without a block list";
      return -1;
    }
  if (xmlLength > (64 << 20) || xml > (uint64_t)file.size
      || xmlLength > (uint64_t)file.size - xml)
    {
      return -1;
    }
  std::string list((size_t)xmlLength, 0);
  if (!file.All(&list[0], xml, list.size()))
    {
      return -1;
    }
  size_t at = list.find("<key>blkx</key>");
  size_t stop = at == std::string::npos ? at : list.find("</array>", at);
  if (stop == std::string::npos)
    {
      return -1;
    }
  std::string names = list.substr(at, stop - at);
  if (names.find("Apple_APFS") != std::string::npos
      || names.find("GPT") != std::string::npos)
    {
      *why = ".dmg made for newer Macs: not readable here";
      return -1;
    }

  long long total = 0;
  while ((at = list.find("<data>", at)) != std::string::npos && at < stop)
    {
      size_t end = list.find("</data>", at);
      std::vector<uint8_t> t;

      if (end == std::string::npos
          || !Base64(list.data() + at + 6, list.data() + end, &t))
        {
          return -1;
        }
      at = end;
      if (t.size() < 204 || memcmp(t.data(), "mish", 4) != 0
          || Be32(&t[200]) > (t.size() - 204) / 40)
        {
          return -1;
        }
      uint64_t first = Be64(&t[8]), base = Be64(&t[24]);
      for (uint32_t i = 0; i < Be32(&t[200]); i++)
        {
          const uint8_t *e = &t[204 + 40 * i];
          uint32_t type = Be32(e);
          uint64_t sector = Be64(e + 8), count = Be64(e + 16);
          uint64_t offset = Be64(e + 24), length = Be64(e + 32);

          if (type == 0xffffffff || type == 0x7ffffffe || count == 0)
            {
              continue;
            }
          if (sector > (uint64_t)*sectors || first > (uint64_t)*sectors - sector
              || count > (uint64_t)*sectors - sector - first)
            {
              return -1;
            }
          total += count;
          if (total > *sectors)
            {
              return -1;
            }
          if (type == 0 || type == 2)
            {
              continue;
            }
          bool known = type == 1 || type == 0x80000004 || type == 0x80000005;
#ifdef BLUE_WITH_BZIP2
          known = known || type == 0x80000006;
#endif
          if (!known)
            {
              *why = ".dmg packed in a way Blue cannot unpack";
              return -1;
            }
          uint64_t size = file.size;
          if (base > size || offset > size - base || fork > size - base - offset
              || length > size - fork - base - offset
              /* Runs are a megabyte or so; all but raw ones are held whole. */
              || (type != 1 && (count > 131072 || length > (65 << 20)))
              || (type == 1 && length > count * 512))
            {
              return -1;
            }
          Run run = { type, (long long)(first + sector), (long long)count,
                      (long long)(fork + base + offset), (long long)length };
          runs->push_back(run);
        }
    }
  return total > 0 ? 2 : -1;
}

/* Apple Data Compression. */
static bool Adc(const std::vector<uint8_t> &in, std::vector<uint8_t> *out)
{
  size_t i = 0, o = 0, size = out->size();

  while (i < in.size() && o < size)
    {
      uint8_t c = in[i++];
      size_t n, back;

      if (c & 0x80)
        {
          n = (c & 0x7f) + 1;
          if (n > in.size() - i || n > size - o)
            {
              return false;
            }
          memcpy(&(*out)[o], &in[i], n);
          i += n;
          o += n;
          continue;
        }
      if (c & 0x40)
        {
          if (in.size() - i < 2)
            {
              return false;
            }
          n = (c & 0x3f) + 4;
          back = ((in[i] << 8) | in[i + 1]) + 1;
          i += 2;
        }
      else
        {
          if (i >= in.size())
            {
              return false;
            }
          n = ((c & 0x3f) >> 2) + 3;
          back = (((c & 3) << 8) | in[i]) + 1;
          i += 1;
        }
      if (back > o || n > size - o)
        {
          return false;
        }
      for (; n > 0; n--, o++)
        {
          (*out)[o] = (*out)[o - back];
        }
    }
  return o == size;
}

static bool UnpackUdif(const File &file, const std::vector<Run> &runs, Out *out)
{
  std::vector<uint8_t> in, bytes;

  for (const Run &r : runs)
    {
      long long at = r.sector * 512, size = r.count * 512;

      if (r.type == 1)
        {
          in.resize(65536);
          for (long long done = 0; done < r.length; )
            {
              size_t n = (size_t)std::min(r.length - done, 65536LL);

              if (!file.All(in.data(), r.offset + done, n)
                  || !out->Write(in.data(), n, at + done))
                {
                  return false;
                }
              done += n;
            }
          continue;
        }
      in.resize((size_t)r.length);
      bytes.assign((size_t)size, 0);
      if (!file.All(in.data(), r.offset, in.size()))
        {
          return false;
        }
      if (r.type == 0x80000004)
        {
          if (!Adc(in, &bytes))
            {
              return false;
            }
        }
      else if (r.type == 0x80000005)
        {
          uLongf n = bytes.size();

          if (uncompress(bytes.data(), &n, in.data(), in.size()) != Z_OK
              || n != bytes.size())
            {
              return false;
            }
        }
#ifdef BLUE_WITH_BZIP2
      else
        {
          unsigned n = bytes.size();

          if (BZ2_bzBuffToBuffDecompress((char *)bytes.data(), &n,
                                         (char *)in.data(), in.size(), 0, 0)
                != BZ_OK || n != bytes.size())
            {
              return false;
            }
        }
#endif
      if (!out->Write(bytes.data(), bytes.size(), at))
        {
          return false;
        }
    }
  return true;
}

/* Cue sheets: the data of a CD's first data track. */

struct Track
{
  std::string bin;
  long long start, sectors;   /* in the bin file */
  int sector, skip;           /* bytes a sector, and before its data */
  bool audio;                 /* audio tracks are left out */
};

/* "name" in the folder "path" is in, whatever its letters' case.  A cue sheet
   never leads out of its folder. */
static std::string Beside(const std::string &path, std::string name)
{
  size_t slash = name.find_last_of("/\\");

  if (slash != std::string::npos)
    {
      name = name.substr(slash + 1);
    }
  slash = path.rfind('/');
  std::string folder = slash == std::string::npos ? "."
    : path.substr(0, slash + 1);
  std::string found;
  DIR *dir = opendir(folder.c_str());

  if (dir == NULL)
    {
      return found;
    }
  if (folder[folder.size() - 1] != '/')
    {
      folder += '/';
    }
  struct dirent *entry;
  while ((entry = readdir(dir)) != NULL)
    {
      if (name == entry->d_name)
        {
          found = folder + entry->d_name;
          break;
        }
      if (strcasecmp(name.c_str(), entry->d_name) == 0)
        {
          found = folder + entry->d_name;
        }
    }
  closedir(dir);
  return found;
}

/* 0 when "file" is not a cue sheet, 2 with the track, -1 with a reason. */
static int Cue(const File &file, const char *path, Track *track,
               const char **why)
{
  struct Line
  {
    std::string file, mode;
    bool binary;
    long long index0, index1;
  };
  std::vector<Line> tracks;
  std::string name;
  bool binary = false;

  if (file.size < 16 || file.size > 65536)
    {
      return 0;
    }
  std::string text((size_t)file.size, 0);
  if (!file.All(&text[0], 0, text.size())
      || text.find('\0') != std::string::npos)
    {
      return 0;
    }
  if (text.compare(0, 3, "\xef\xbb\xbf") == 0)
    {
      text.erase(0, 3);
    }
  for (size_t at = 0; at < text.size(); )
    {
      size_t end = text.find('\n', at);
      end = end == std::string::npos ? text.size() : end;
      std::string line = text.substr(at, end - at);
      at = end + 1;

      size_t begin = line.find_first_not_of(" \t\r");
      if (begin == std::string::npos)
        {
          continue;
        }
      line = line.substr(begin, line.find_last_not_of(" \t\r") + 1 - begin);
      char word[16] = "", mode[16] = "";
      int number, m, s, f;
      sscanf(line.c_str(), "%15s", word);
      if (strcasecmp(word, "FILE") == 0)
        {
          size_t space = line.rfind(' ');
          if (space == std::string::npos || space < 5)
            {
              return 0;
            }
          name = line.substr(5, space - 5);
          if (name.size() >= 2 && name[0] == '"'
              && name[name.size() - 1] == '"')
            {
              name = name.substr(1, name.size() - 2);
            }
          binary = strcasecmp(line.c_str() + space + 1, "BINARY") == 0;
        }
      else if (strcasecmp(word, "TRACK") == 0)
        {
          if (name.empty()
              || sscanf(line.c_str(), "%*s %d %15s", &number, mode) != 2)
            {
              return 0;
            }
          Line t = { name, mode, binary, -1, -1 };
          tracks.push_back(t);
        }
      else if (strcasecmp(word, "INDEX") == 0 && !tracks.empty()
               && sscanf(line.c_str(), "%*s %d %d:%d:%d",
                         &number, &m, &s, &f) == 4
               && m >= 0 && m < 1000 && s >= 0 && s < 60 && f >= 0 && f < 75)
        {
          long long frames = (m * 60LL + s) * 75 + f;

          if (number == 0)
            {
              tracks.back().index0 = frames;
            }
          else if (number == 1)
            {
              tracks.back().index1 = frames;
            }
        }
    }
  if (tracks.empty())
    {
      return 0;
    }

  static const struct { const char *mode; int sector, skip; } modes[] = {
    { "MODE1/2352", 2352, 16 }, { "MODE1/2048", 2048, 0 },
    { "MODE2/2352", 2352, 24 }, { "MODE2/2336", 2336, 8 },
    { "MODE2/2048", 2048, 0 } };
  size_t i;
  int sector = 0, skip = 0;
  for (i = 0; i < tracks.size() && sector == 0; i++)
    {
      for (const auto &m : modes)
        {
          if (strcasecmp(tracks[i].mode.c_str(), m.mode) == 0)
            {
              sector = m.sector;
              skip = m.skip;
            }
        }
    }
  if (sector == 0)
    {
      *why = "CD without a data track (audio)";
      return -1;
    }
  const Line &data = tracks[--i];
  *why = "Cue sheet laid out in a way Blue cannot read";
  if (!data.binary || data.index1 < 0
      || (i > 0 && tracks[i - 1].file == data.file))
    {
      return -1;
    }
  track->bin = Beside(path, data.file);
  File bin;
  if (track->bin.empty() || !bin.Open(track->bin.c_str()))
    {
      *why = "Cue sheet whose .bin file is not beside it";
      return -1;
    }
  track->start = data.index1;
  track->sector = sector;
  track->skip = skip;
  track->audio = tracks.size() > 1;
  long long end = bin.size / sector;
  if (i + 1 < tracks.size() && tracks[i + 1].file == data.file)
    {
      long long next = tracks[i + 1].index0 >= 0 ? tracks[i + 1].index0
        : tracks[i + 1].index1;

      if (next < 0 || next > end)
        {
          *why = "CD image that is cut short";
          return -1;
        }
      end = next;
    }
  else if (bin.size % sector != 0)
    {
      *why = "CD image that is cut short";
      return -1;
    }
  track->sectors = end - track->start;
  if (track->sectors <= 16)
    {
      return -1;
    }
  return 2;
}

enum Kind { Nothing, Direct, CueSheet, Dmg, Gzip, Zipped, RawMode2 };

struct Found
{
  Kind kind;
  Track track;
  std::vector<Run> runs;
  long long sectors;
  Entry entry;
};

/* Formats that are known and not taken. */
static const char *Refused(const std::vector<uint8_t> &head)
{
  static const struct { const char *magic; size_t length; const char *why; }
  list[] = {
    { "encrcdsa", 8, "Encrypted disk image" },
    { "cdsaencr", 8, "Encrypted disk image" },
    { "sprs", 4, "Sparse disk image (.sparseimage)" },
    { "QFI\xfb", 4, "QEMU disk image (qcow): convert it to raw" },
    { "KDMV", 4, "VMware disk image: convert it to raw" },
    { "conectix", 8, "Virtual PC disk image (.vhd): convert it to raw" },
    { "vhdxfile", 8, "Hyper-V disk image: convert it to raw" },
    { "<<< Oracle VM VirtualBox", 24, "VirtualBox disk: convert it to raw" } };

  for (const auto &f : list)
    {
      if (head.size() >= f.length
          && memcmp(head.data(), f.magic, f.length) == 0)
        {
          return f.why;
        }
    }
  return NULL;
}

static bool Blank(const File &file, const std::vector<uint8_t> &head)
{
  uint8_t block[512];

  if (file.size < 409600 || file.size > Largest || file.size % 512 != 0)
    {
      return false;
    }
  for (uint8_t b : head)
    {
      if (b != 0)
        {
          return false;
        }
    }
  for (long long at : { file.size / 2 / 512 * 512, file.size - 512 })
    {
      if (!file.All(block, at, 512)
          || std::count(block, block + 512, 0) != 512)
        {
          return false;
        }
    }
  return true;
}

static int Examine(const File &file, const char *path, BlueImageInfo *info,
                   Found *found)
{
  std::vector<uint8_t> head = file.Start(0, file.size);
  const char *why = Refused(head);

  found->kind = Nothing;
  memset(info, 0, sizeof(*info));
  if (why != NULL)
    {
      return No(info, why);
    }

  int result = Udif(file, &found->runs, &found->sectors, &why);
  if (result < 0)
    {
      return No(info, why);
    }
  if (result > 0)
    {
      found->kind = Dmg;
      Say(info, "Compressed disk image (.dmg)");
      return 2;
    }

  result = Cue(file, path, &found->track, &why);
  if (result < 0)
    {
      return No(info, why);
    }
  if (result > 0)
    {
      found->kind = CueSheet;
      info->cd = 1;
      Say(info, found->track.audio ? "CD (audio tracks left out)" : "CD");
      return 2;
    }

  if (head.size() > 18 && head[0] == 0x1f && head[1] == 0x8b && head[2] == 8)
    {
      std::vector<uint8_t> in;
      BlueImageInfo inner;

      Inflate(file, 0, file.size, 31, [&](const uint8_t *p, size_t n) {
        in.insert(in.end(), p, p + std::min(n, HeadSize - in.size()));
        return in.size() < HeadSize;
      });
      if (Plain(in, -1, &inner) == 0)
        {
          return No(info, inner.what);
        }
      found->kind = Gzip;
      *info = inner;
      info->offset = info->length = info->sector = info->writable = 0;
      Say(info, std::string("Compressed ") + inner.what);
      return 2;
    }

  if (head.size() >= 4 && Le32(head.data()) == 0x04034b50)
    {
      BlueImageInfo inner;

      if (Zip(file, &found->entry, &inner) != 2)
        {
          return No(info, inner.what);
        }
      found->kind = Zipped;
      *info = inner;
      info->offset = info->length = info->sector = info->writable = 0;
      Say(info, std::string("Zipped ") + inner.what);
      return 2;
    }

  result = Plain(head, file.size, info);
  if (result == 2)
    {
      found->kind = RawMode2;
    }
  else if (result == 1)
    {
      found->kind = Direct;
      /* A raw CD's volume says more than its sync marks. */
      if (info->sector == 2352)
        {
          std::vector<uint8_t> data;
          uint8_t block[2048];
          BlueImageInfo inner;

          for (long long i = 0; i < (long long)HeadSize / 2048
                 && file.All(block, i * 2352 + 16, 2048); i++)
            {
              data.insert(data.end(), block, block + 2048);
            }
          if (Volume(data.data(), data.size(), file.size / 2352 * 2048, &inner))
            {
              info->mfs = inner.mfs;
              Say(info, inner.cd ? inner.what : "CD");
            }
        }
    }
  else if (info->what[0] == 0 && Blank(file, head))
    {
      const char *floppy = FloppyName(file.size);

      found->kind = Direct;
      info->writable = 1;
      Say(info, floppy ? std::string("Blank ") + floppy : "Blank disk");
      return 1;
    }
  return result;
}

int BlueImageProbe(const char *path, BlueImageInfo *info)
{
  File file;
  Found found;

  memset(info, 0, sizeof(*info));
  try
    {
      return file.Open(path) ? Examine(file, path, info, &found) : 0;
    }
  catch (...)
    {
      return No(info, "Not enough memory to read it");
    }
}

/* Sectors of "size" bytes, 2048 of each from "skip" on. */
static bool Sectors(const File &from, long long start, long long count,
                    int size, int skip, Out *out)
{
  std::vector<uint8_t> sector(size);

  for (long long i = 0; i < count; i++)
    {
      if (!from.All(sector.data(), (start + i) * size, size))
        {
          out->error = "The CD image is cut short";
          return false;
        }
      if (!out->Write(sector.data() + skip, 2048, i * 2048))
        {
          return false;
        }
    }
  return true;
}

static int Unpack(const char *path, const char *to, std::string *error)
{
  File file;
  Found found;
  BlueImageInfo info;
  struct stat st;

  if (!file.Open(path))
    {
      *error = "The file cannot be read";
      return 0;
    }
  int result = Examine(file, path, &info, &found);
  if (result != 2)
    {
      *error = result == 0 && info.what[0] ? info.what
        : "There is nothing to unpack";
      return 0;
    }
  struct stat own;
  if (stat(to, &st) == 0
      && ((fstat(file.fd, &own) == 0 && own.st_dev == st.st_dev
           && own.st_ino == st.st_ino) || !S_ISREG(st.st_mode)))
    {
      *error = "It cannot be unpacked onto that";
      return 0;
    }
  if (BlueImageInUse(to, 1))
    {
      *error = "The image to be replaced is in use";
      return 0;
    }

  Out out;
  long long size = 0;
  bool good = false;

  if (!out.Open(to))
    {
      *error = out.error;
      return 0;
    }
  if (found.kind == CueSheet)
    {
      File bin;
      const Track &t = found.track;

      size = t.sectors * 2048;
      good = bin.Open(t.bin.c_str())
        && Sectors(bin, t.start, t.sectors, t.sector, t.skip, &out);
    }
  else if (found.kind == RawMode2)
    {
      size = file.size / 2352 * 2048;
      good = Sectors(file, 0, file.size / 2352, 2352, 24, &out);
    }
  else if (found.kind == Dmg)
    {
      size = found.sectors * 512;
      good = UnpackUdif(file, found.runs, &out);
    }
  else
    {
      bool zip = found.kind == Zipped;
      const Entry &e = found.entry;
      long long limit = zip ? e.size : Largest;
      uLong crc = crc32(0, NULL, 0);
      bool wrote = true;
      Sink sink = [&](const uint8_t *p, size_t n) {
        wrote = (long long)n <= limit - size && out.Write(p, n, size);
        if (wrote)
          {
            size += n;
            crc = crc32(crc, p, n);
          }
        return wrote;
      };

      if (zip && e.method == 0)
        {
          std::vector<uint8_t> bytes(65536);

          for (long long done = 0; done < e.size && wrote; )
            {
              size_t n = (size_t)std::min(e.size - done, 65536LL);

              if (!file.All(bytes.data(), e.data + done, n))
                {
                  break;
                }
              sink(bytes.data(), n);
              done += n;
            }
          good = true;
        }
      else
        {
          good = Inflate(file, zip ? e.data : 0, zip ? e.packed : file.size,
                         zip ? -15 : 31, sink);
        }
      good = good && wrote && (!zip || (size == e.size && crc == e.crc));
    }

  if (!good || !out.Finish(to, size))
    {
      *error = out.error.empty() ? "The file is damaged or cut short"
        : out.error;
      return 0;
    }
  return 1;
}

int BlueImageUnpack(const char *path, const char *out, char *error,
                    size_t errorLength)
{
  std::string why;
  int done = 0;

  try
    {
      done = Unpack(path, out, &why);
    }
  catch (...)
    {
      why = "Not enough memory to unpack it";
    }
  if (error != NULL && errorLength > 0)
    {
      snprintf(error, errorLength, "%s", why.c_str());
    }
  return done;
}

int BlueImageInUse(const char *path, int forWriting)
{
  File file;

  /* Closing the file gives the lock back at once. */
  return file.Open(path)
    && flock(file.fd, (forWriting ? LOCK_EX : LOCK_SH) | LOCK_NB) != 0
    && errno == EWOULDBLOCK;
}
