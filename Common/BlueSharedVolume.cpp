/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* See BlueSharedVolume.h.  The layout of an HFS volume is the one in Inside
   Macintosh: Files. */

#include "BlueSharedVolume.h"
#include "BlueMacName.h"
#include "BlueReach.h"

#include <algorithm>
#include <cerrno>
#include <cstdint>
#include <ctime>
#include <fcntl.h>
#include <map>
#include <set>
#include <string>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>
#include <vector>

namespace {

typedef std::vector<uint8_t> Bytes;
using std::string;

const int ItemMax = 20000;
const uint64_t ByteMax = 2ULL << 30;
const uint32_t RootID = 2, FirstID = 16;
const size_t NodeSize = 512;
const char FinfoAttribute[] = "user.com.apple.FinderInfo";

/* Where each character goes in the order of the catalog, which takes no
   notice of case. */
const uint8_t Order[256] = {
    0,   1,   2,   3,   4,   5,   6,   7,   8,   9,  10,  11,
   12,  13,  14,  15,  16,  17,  18,  19,  20,  21,  22,  23,
   24,  25,  26,  27,  28,  29,  30,  31,  32,  33,  34,  39,
   40,  41,  42,  43,  46,  47,  48,  49,  50,  51,  52,  53,
   54,  55,  56,  57,  58,  59,  60,  61,  62,  63,  64,  65,
   66,  67,  68,  69,  70,  71,  81,  82,  84,  85,  90,  91,
   92,  93,  98,  99, 100, 101, 102, 104, 113, 114, 115, 116,
  118, 119, 124, 125, 126, 127, 129, 130, 131, 132, 133, 134,
   77,  71,  81,  82,  84,  85,  90,  91,  92,  93,  98,  99,
  100, 101, 102, 104, 113, 114, 115, 116, 118, 119, 124, 125,
  126, 127, 129, 135, 136, 137, 138, 139,  73,  75,  83,  86,
  103, 105, 120,  78,  72,  79,  73,  74,  75,  83,  86,  87,
   88,  89,  94,  95,  96,  97, 103, 109, 110, 111, 105, 106,
  121, 122, 123, 120, 140, 141, 142, 143, 144, 145, 146, 117,
  147, 148, 149, 150, 151, 152,  76, 107, 153, 154, 155, 156,
  157, 158, 159, 160, 161, 162, 163,  80, 112, 164,  76, 107,
  165, 166, 167, 168, 169, 170, 171,  37,  38, 172,  32,  72,
   74, 106, 108, 108, 173, 174,  35,  36,  44,  45, 175, 176,
  128, 177, 178, 179, 180, 181, 182, 183, 184, 185, 186, 187,
  188, 189, 190, 191, 192, 193, 194, 195, 196, 197, 198, 199,
  200, 201, 202, 203, 204, 205, 206, 207, 208, 209, 210, 211,
  212, 213, 214, 215
};

/* Names as they are compared in the catalog. */
string Folded(const string &name)
{
  string key;

  for (unsigned char c : name)
    key += (char)Order[c];
  return key;
}

void Put16(uint8_t *p, uint32_t v) { p[0] = v >> 8; p[1] = v; }
void Put32(uint8_t *p, uint32_t v) { Put16(p, v >> 16); Put16(p + 2, v); }
uint32_t Get16(const uint8_t *p) { return (p[0] << 8) | p[1]; }
uint32_t Get32(const uint8_t *p) { return (Get16(p) << 16) | Get16(p + 2); }

/* Seconds since 1904, in local time. */
uint32_t MacTime(time_t t)
{
  struct tm local;

  localtime_r(&t, &local);
  return (uint32_t)(t + local.tm_gmtoff + 2082844800LL);
}

uint64_t Hash(const void *data, size_t n, uint64_t h = 14695981039346656037ULL)
{
  const uint8_t *p = static_cast<const uint8_t *>(data);

  for (size_t i = 0; i < n; i++)
    h = (h ^ p[i]) * 1099511628211ULL;
  return h;
}

/* ---- Host files ---- */

string Join(const string &folder, const string &name)
{
  return folder.empty() ? name : folder + "/" + name;
}

string Folder(const string &path)
{
  size_t slash = path.rfind('/');
  return slash == string::npos ? "" : path.substr(0, slash);
}

string Leaf(const string &path)
{
  size_t slash = path.rfind('/');
  return slash == string::npos ? path : path.substr(slash + 1);
}

/* The file beside "path" that holds something of it. */
string Helper(const string &path, const char *kind)
{
  return Folder(path) + "/" + kind + "/" + Leaf(path);
}

bool Exists(const string &path)
{
  struct stat st;
  return lstat(path.c_str(), &st) == 0;
}

bool ReadFile(const string &path, Bytes &data, uint64_t max = ByteMax)
{
  struct stat st;
  int fd = open(path.c_str(), O_RDONLY | O_NONBLOCK);

  data.clear();
  if (fd < 0)
    return false;
  bool ok = fstat(fd, &st) == 0 && S_ISREG(st.st_mode)
    && (uint64_t)st.st_size <= max;
  if (ok)
    {
      data.resize(st.st_size);
      size_t done = 0;
      while (ok && done < data.size())
        {
          ssize_t n = read(fd, data.data() + done, data.size() - done);
          ok = n > 0;
          done += ok ? n : 0;
        }
    }
  close(fd);
  return ok;
}

bool WriteAll(int fd, const void *data, size_t n)
{
  const uint8_t *p = static_cast<const uint8_t *>(data);

  while (n > 0)
    {
      ssize_t done = write(fd, p, n);
      if (done <= 0)
        return false;
      p += done;
      n -= done;
    }
  return true;
}

Bytes Attribute(const string &path, const char *name)
{
  ssize_t n = getxattr(path.c_str(), name, NULL, 0);
  Bytes data(n > 0 ? n : 0);

  if (n > 0 && getxattr(path.c_str(), name, data.data(), n) != n)
    data.clear();
  return data;
}

/* An entry of the AppleDouble file "._name": 2 is the resource fork, 9 the
   Finder information. */
Bytes Sidecar(const string &path, uint32_t wanted)
{
  Bytes d;

  if (!ReadFile(Folder(path) + "/._" + Leaf(path), d, 64 << 20)
      || d.size() < 26 || Get32(d.data()) != 0x00051607)
    return Bytes();
  unsigned count = Get16(&d[24]);
  for (unsigned i = 0; i < count && 26 + 12 * (i + 1) <= d.size(); i++)
    {
      const uint8_t *entry = &d[26 + 12 * i];
      uint32_t offset = Get32(entry + 4), size = Get32(entry + 8);

      if (Get32(entry) == wanted && offset <= d.size()
          && size <= d.size() - offset)
        return Bytes(d.begin() + offset, d.begin() + offset + size);
    }
  return Bytes();
}

Bytes ResourceFork(const string &path)
{
  Bytes fork;

  if (!ReadFile(Helper(path, ".rsrc"), fork, 64 << 20))
    fork = Attribute(path, "user.com.apple.ResourceFork");
  if (fork.empty())
    fork = Sidecar(path, 2);
  return fork;
}

Bytes FinderInfo(const string &path)
{
  static const struct { const char *extension, *type; } Types[] = {
    {"txt", "TEXTttxt"}, {"jpg", "JPEGogle"}, {"jpeg", "JPEGogle"},
    {"gif", "GIFfogle"}, {"png", "PNGfogle"}, {"tif", "TIFFogle"},
    {"pdf", "PDF CARO"}, {"htm", "TEXTMOSS"}, {"html", "TEXTMOSS"},
    {"sit", "SITDSIT!"}, {"hqx", "TEXTSITx"}, {"bin", "SITDSITx"},
    {"cpt", "PACTSITx"}, {"zip", "ZIP SITx"}, {"mov", "MooVTVOD"},
    {"mp3", "MPG3TVOD"}, {"aif", "AIFFTVOD"}, {"rtf", "TEXTMSWD"},
  };
  Bytes info;

  if (!ReadFile(Helper(path, ".finf"), info, 4096) || info.size() < 16)
    info = Attribute(path, FinfoAttribute);
  if (info.size() < 16)
    info = Sidecar(path, 9);
  if (info.size() >= 16)
    {
      info.resize(32);
      return info;
    }
  info.assign(32, 0);
  string name = Leaf(path);
  size_t dot = name.rfind('.');
  if (dot != string::npos)
    for (const auto &t : Types)
      if (strcasecmp(name.c_str() + dot + 1, t.extension) == 0)
        memcpy(info.data(), t.type, 8);
  return info;
}

/* A path in the same folder that is not taken: "path", or with "mark" and a
   number before the extension. */
string Free(const string &path, const string &mark)
{
  string folder = Folder(path), name = Leaf(path), extension;
  size_t dot = name.rfind('.');

  if (dot != string::npos && dot > 0 && name.size() - dot <= 8)
    {
      extension = name.substr(dot);
      name.resize(dot);
    }
  for (int i = 1;; i++)
    {
      string suffix = mark;

      if (i > 1)
        suffix += " " + std::to_string(i);
      string candidate = Join(folder, name + suffix + extension);
      if (!Exists(candidate))
        return candidate;
    }
}

/* Moves a file or folder, and what is kept beside it, to a name that is not
   taken. */
bool Move(const string &from, const string &to)
{
  if (Exists(to) || rename(from.c_str(), to.c_str()) != 0)
    return false;
  const char *kinds[] = { ".rsrc", ".finf" };
  for (const char *kind : kinds)
    {
      string helper = Helper(from, kind);

      if (Exists(helper))
        {
          mkdir((Folder(to) + "/" + kind).c_str(), 0777);
          rename(helper.c_str(), Helper(to, kind).c_str());
          rmdir((Folder(from) + "/" + kind).c_str());
        }
    }
  string sidecar = Folder(from) + "/._" + Leaf(from);
  if (Exists(sidecar))
    rename(sidecar.c_str(), (Folder(to) + "/._" + Leaf(to)).c_str());
  return true;
}

/* Puts "data" at "path" in one step.  With "replace" the file there keeps its
   permissions and attributes; else there must be none. */
bool Put(const string &path, const Bytes &data, bool replace)
{
  string temporary = Folder(path) + "/.blue-XXXXXX";
  struct stat st;
  int fd = mkstemp(&temporary[0]);

  if (fd < 0)
    return false;
  mode_t mask = umask(0);
  umask(mask);
  bool there = replace && stat(path.c_str(), &st) == 0;
  bool ok = WriteAll(fd, data.data(), data.size())
    && fchmod(fd, there ? st.st_mode & 07777 : 0666 & ~mask) == 0
    && fsync(fd) == 0;
  if (ok && there)
    {
      char names[4096];
      ssize_t n = listxattr(path.c_str(), names, sizeof(names));

      for (ssize_t i = 0; i < n; i += strlen(names + i) + 1)
        {
          Bytes value = Attribute(path, names + i);
          fsetxattr(fd, names + i, value.data(), value.size(), 0);
        }
    }
  close(fd);
  if (ok && replace)
    ok = rename(temporary.c_str(), path.c_str()) == 0;
  else if (ok)
    {
      /* A link never takes the place of a file that appeared meanwhile; not
         every file system has them. */
      ok = link(temporary.c_str(), path.c_str()) == 0
        || (errno != EEXIST && !Exists(path)
            && rename(temporary.c_str(), path.c_str()) == 0);
    }
  unlink(temporary.c_str());
  return ok;
}

bool PutFork(const string &path, const Bytes &fork)
{
  string helper = Helper(path, ".rsrc");

  if (fork.empty() && ResourceFork(path).empty())
    return true;
  mkdir((Folder(path) + "/.rsrc").c_str(), 0777);
  return Put(helper, fork, true);
}

/* ---- What is on the volume ---- */

struct Item
{
  uint32_t id = 0, parent = 0;
  bool folder = false;
  string name;                  /* the guest's */
  string path;                  /* the host's, in the shared folder */
  uint64_t size = 0, data = 0, fork = 0;        /* size and hashes */
  Bytes info;                   /* 32 bytes of Finder information */
  Bytes rsrc;
  uint32_t modified = 0;
  uint32_t start = 0, blocks = 0, rsrcStart = 0, rsrcBlocks = 0;
  int valence = 0;
};

/* The list keeps names and paths as hexadecimal, as they may hold anything. */
string Hex(const string &s)
{
  static const char digits[] = "0123456789abcdef";
  string out = "-";

  for (unsigned char c : s)
    {
      out += digits[c >> 4];
      out += digits[c & 15];
    }
  return out;
}

string Unhex(const char *s)
{
  string out;

  for (s++; s[0] != 0 && s[1] != 0; s += 2)
    {
      char byte[3] = { s[0], s[1], 0 };
      out += (char)strtol(byte, NULL, 16);
    }
  return out;
}

/* ---- Making the volume ---- */

struct Scan
{
  std::vector<Item> items;
  uint64_t bytes = 0;
  int left = 0;
  uint32_t nextID = FirstID;
};

void ScanFolder(Scan &scan, const string &root, const string &path,
                uint32_t id, int depth)
{
  DIR *d = opendir(Join(root, path).c_str());
  std::vector<string> names;
  std::set<string> taken;
  struct dirent *entry;

  if (d == NULL)
    return;
  while ((entry = readdir(d)) != NULL)
    if (entry->d_name[0] != '.')
      names.push_back(entry->d_name);
  closedir(d);
  std::sort(names.begin(), names.end());
  if (id == RootID)
    {
      /* The guest keeps these for itself. */
      taken.insert(Folded("Desktop Folder"));
      taken.insert(Folded("Trash"));
      taken.insert(Folded("Desktop DB"));
      taken.insert(Folded("Desktop DF"));
    }
  for (const string &name : names)
    {
      Item item;
      char mac[BlueMacNameSize];
      struct stat st, link;

      item.path = Join(path, name);
      string full = Join(root, item.path);
      if ((int)scan.items.size() >= ItemMax || depth > 64
          || lstat(full.c_str(), &link) != 0 || stat(full.c_str(), &st) != 0
          || !BlueReachable(root.c_str(), full.c_str())
          || (S_ISLNK(link.st_mode) && !S_ISREG(st.st_mode))
          || !(S_ISREG(st.st_mode) || S_ISDIR(st.st_mode)))
        {
          scan.left++;
          continue;
        }
      BlueMacName(name.c_str(), mac);
      item.name = mac;
      std::replace(item.name.begin(), item.name.end(), ':', '/');
      for (int i = 2; taken.count(Folded(item.name)); i++)
        {
          string suffix = "#" + std::to_string(i);
          item.name = item.name.substr(0, 31 - suffix.size()) + suffix;
        }
      item.folder = S_ISDIR(st.st_mode);
      item.parent = id;
      item.modified = MacTime(st.st_mtime);
      if (item.folder)
        item.info.assign(32, 0);
      else
        {
          item.size = st.st_size;
          item.info = FinderInfo(full);
          item.rsrc = ResourceFork(full);
          if (scan.bytes + item.size + item.rsrc.size() > ByteMax
              || access(full.c_str(), R_OK) != 0)
            {
              scan.left++;
              continue;
            }
          scan.bytes += item.size + item.rsrc.size();
        }
      taken.insert(Folded(item.name));
      item.id = scan.nextID++;
      scan.items.push_back(item);
      if (item.folder)
        ScanFolder(scan, root, item.path, item.id, depth + 1);
    }
}

/* A record of a B-tree: the key, and what it stands for. */
struct Record
{
  uint32_t parent;
  string name;
  Bytes data;
};

/* The key, padded so that what follows starts on an even byte.  In index
   nodes keys all have the longest length. */
Bytes Key(const Record &r, bool index)
{
  size_t length = index ? 37 : 6 + r.name.size();
  Bytes key((length + 2) & ~(size_t)1, 0);

  key[0] = length;
  Put32(&key[2], r.parent);
  key[6] = r.name.size();
  std::copy(r.name.begin(), r.name.end(), key.begin() + 7);
  return key;
}

Bytes Node(int type, int height, const std::vector<Bytes> &records,
           uint32_t next, uint32_t previous)
{
  Bytes node(NodeSize, 0);
  size_t at = 14;

  Put32(&node[0], next);
  Put32(&node[4], previous);
  node[8] = type;
  node[9] = height;
  Put16(&node[10], records.size());
  for (size_t i = 0; i < records.size(); i++)
    {
      Put16(&node[NodeSize - 2 * (i + 1)], at);
      std::copy(records[i].begin(), records[i].end(), node.begin() + at);
      at += records[i].size();
    }
  Put16(&node[NodeSize - 2 * (records.size() + 1)], at);
  return node;
}

/* A B-tree of at least "minimum" nodes, in a whole number of "unit"s. */
Bytes Tree(const std::vector<Record> &records, int keyLength, size_t minimum,
           size_t unit)
{
  struct Level { std::vector<Record> first; std::vector<std::vector<Bytes>> nodes; };
  std::vector<Level> levels;
  std::vector<Record> entries = records;

  while (!entries.empty())
    {
      Level level;
      size_t used = NodeSize;
      bool index = !levels.empty();

      for (const Record &r : entries)
        {
          Bytes bytes = Key(r, index);
          bytes.insert(bytes.end(), r.data.begin(), r.data.end());
          if (used + bytes.size() + 2 > NodeSize)
            {
              level.nodes.push_back(std::vector<Bytes>());
              level.first.push_back(r);
              used = 16;
            }
          used += bytes.size() + 2;
          level.nodes.back().push_back(bytes);
        }
      levels.push_back(level);
      if (level.nodes.size() == 1)
        break;
      entries = level.first;
      for (Record &r : entries)
        r.data.assign(4, 0);    /* the node number, put in below */
    }

  size_t used = 1;
  for (const Level &level : levels)
    used += level.nodes.size();
  size_t total = std::max(minimum, used + used / 2 + 16), maps = 0;
  for (;;)
    {
      total = (total * NodeSize + unit - 1) / unit * unit / NodeSize;
      size_t need = total > 2048 ? (total - 2048 + 3935) / 3936 : 0;
      if (need == maps && used + maps <= total)
        break;
      maps = need;
      total = std::max(total, used + maps);
    }

  Bytes tree(total * NodeSize, 0);
  uint32_t number = 1 + maps, root = 0, firstLeaf = 0, lastLeaf = 0;
  std::vector<uint32_t> below;
  for (size_t h = 0; h < levels.size(); h++)
    {
      std::vector<uint32_t> here;
      size_t child = 0, count = levels[h].nodes.size();

      for (size_t i = 0; i < count; i++)
        {
          std::vector<Bytes> &node = levels[h].nodes[i];

          if (h > 0)
            for (Bytes &r : node)
              Put32(&r[r.size() - 4], below[child++]);
          Bytes bytes = Node(h == 0 ? 0xff : 0, h + 1, node,
                             i + 1 < count ? number + 1 : 0,
                             i > 0 ? number - 1 : 0);
          std::copy(bytes.begin(), bytes.end(), tree.begin() + number * NodeSize);
          here.push_back(number++);
        }
      if (h == 0)
        {
          firstLeaf = here.front();
          lastLeaf = here.back();
        }
      root = here.back();
      below = here;
    }

  /* The header node, and the map of the nodes in use. */
  Bytes header(106, 0), reserved(128, 0), map(256, 0);
  Put16(&header[0], levels.size());
  Put32(&header[2], root);
  Put32(&header[6], records.size());
  Put32(&header[10], firstLeaf);
  Put32(&header[14], lastLeaf);
  Put16(&header[18], NodeSize);
  Put16(&header[20], keyLength);
  Put32(&header[22], total);
  Put32(&header[26], total - number);
  for (uint32_t i = 0; i < number && i < 2048; i++)
    map[i / 8] |= 0x80 >> (i % 8);
  Bytes node = Node(1, 0, { header, reserved, map }, maps > 0 ? 1 : 0, 0);
  std::copy(node.begin(), node.end(), tree.begin());
  for (size_t m = 0; m < maps; m++)
    {
      /* 492 bytes, which leaves two of the node unused. */
      Bytes bits(492, 0);
      size_t base = 2048 + m * 3936;
      for (size_t i = base; i < number && i < base + 3936; i++)
        bits[(i - base) / 8] |= 0x80 >> ((i - base) % 8);
      Bytes more = Node(2, 0, { bits }, m + 1 < maps ? m + 2 : 0, 0);
      std::copy(more.begin(), more.end(), tree.begin() + (1 + m) * NodeSize);
    }
  return tree;
}

Bytes FolderRecord(const Item &item)
{
  Bytes r(70, 0);

  r[0] = 1;
  Put16(&r[4], item.valence);
  Put32(&r[6], item.id);
  Put32(&r[10], item.modified);
  Put32(&r[14], item.modified);
  return r;
}

Bytes FileRecord(const Item &item, uint32_t blockSize)
{
  Bytes r(102, 0);

  r[0] = 2;
  memcpy(&r[4], item.info.data(), 16);
  Put32(&r[20], item.id);
  Put32(&r[26], item.size);
  Put32(&r[30], item.blocks * blockSize);
  Put32(&r[36], item.rsrc.size());
  Put32(&r[40], item.rsrcBlocks * blockSize);
  Put32(&r[44], item.modified);
  Put32(&r[48], item.modified);
  memcpy(&r[56], &item.info[16], 16);
  Put16(&r[74], item.start);
  Put16(&r[76], item.blocks);
  Put16(&r[86], item.rsrcStart);
  Put16(&r[88], item.rsrcBlocks);
  return r;
}

int Create(const string &folder, const string &image, string name,
           uint64_t spare)
{
  char real[PATH_MAX];
  struct stat st;
  Scan scan;

  if (realpath(folder.c_str(), real) == NULL || strcmp(real, "/") == 0
      || stat(real, &st) != 0 || !S_ISDIR(st.st_mode))
    return -1;
  string root = real;
  Item top;
  top.id = RootID;
  top.parent = 1;
  top.folder = true;
  top.name = name.substr(0, 27);
  top.modified = MacTime(st.st_mtime);
  ScanFolder(scan, root, "", RootID, 0);
  scan.items.insert(scan.items.begin(), top);

  /* Blocks are as small as their 16 bit numbers allow. */
  uint64_t catalogRoom = (scan.items.size() + 2000) * 512ULL;
  uint32_t blockSize = 4096;
  while ((scan.bytes + spare + 2 * catalogRoom
          + (uint64_t)scan.items.size() * 2 * blockSize) / blockSize > 65000)
    blockSize += 4096;

  std::map<uint32_t, size_t> byID;
  for (size_t i = 0; i < scan.items.size(); i++)
    byID[scan.items[i].id] = i;
  uint32_t block = 0, files = 0, folders = 0, rootFiles = 0, rootFolders = 0;
  uint32_t extentsBlocks = (65536 + blockSize - 1) / blockSize;
  block = extentsBlocks;

  /* The catalog's size does not depend on where the files are. */
  auto catalog = [&]() {
    std::vector<Record> records;

    for (const Item &item : scan.items)
      {
        records.push_back({ item.parent, item.name,
                            item.folder ? FolderRecord(item)
                                        : FileRecord(item, blockSize) });
        if (item.folder)
          {
            Bytes thread(46, 0);
            thread[0] = 3;
            Put32(&thread[10], item.parent);
            thread[14] = item.name.size();
            std::copy(item.name.begin(), item.name.end(), thread.begin() + 15);
            records.push_back({ item.id, "", thread });
          }
      }
    std::sort(records.begin(), records.end(),
              [](const Record &a, const Record &b) {
                return a.parent != b.parent ? a.parent < b.parent
                  : Folded(a.name) < Folded(b.name);
              });
    return Tree(records, 37, 1024, blockSize);
  };

  for (const Item &item : scan.items)
    if (item.id != RootID)
      {
        scan.items[byID[item.parent]].valence++;
        item.folder ? folders++ : files++;
        if (item.parent == RootID)
          item.folder ? rootFolders++ : rootFiles++;
      }
  uint32_t catalogStart = block;
  uint32_t catalogBlocks = catalog().size() / blockSize;
  block += catalogBlocks;
  for (Item &item : scan.items)
    if (!item.folder)
      {
        item.blocks = (item.size + blockSize - 1) / blockSize;
        item.start = item.blocks ? block : 0;
        block += item.blocks;
        item.rsrcBlocks = (item.rsrc.size() + blockSize - 1) / blockSize;
        item.rsrcStart = item.rsrcBlocks ? block : 0;
        block += item.rsrcBlocks;
      }

  uint64_t blocks = block + spare / blockSize;
  if (blocks > 65535)
    return -1;
  uint32_t bitmapSectors = (blocks + 4095) / 4096;
  uint32_t firstBlock = 3 + bitmapSectors;
  uint64_t sectors = firstBlock + blocks * (blockSize / 512) + 2;

  int fd = open(image.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0600);
  if (fd < 0)
    return -1;
  bool ok = ftruncate(fd, sectors * 512) == 0;
  auto at = [&](uint32_t b) { return (off_t)firstBlock * 512 + (off_t)b * blockSize; };
  auto put = [&](const Bytes &d, off_t where) {
    ok = ok && (d.empty() || pwrite(fd, d.data(), d.size(), where) == (ssize_t)d.size());
  };

  /* The files first: their sizes are those of what could be read. */
  Bytes buffer(1 << 20);
  for (Item &item : scan.items)
    {
      if (item.folder)
        continue;
      int from = open(Join(root, item.path).c_str(), O_RDONLY | O_NONBLOCK);
      uint64_t done = 0, hash = Hash(NULL, 0);
      while (from >= 0 && done < item.size)
        {
          ssize_t n = read(from, buffer.data(),
                           std::min<uint64_t>(buffer.size(), item.size - done));
          if (n <= 0)
            break;
          ok = ok && pwrite(fd, buffer.data(), n, at(item.start) + done) == n;
          hash = Hash(buffer.data(), n, hash);
          done += n;
        }
      if (from >= 0)
        close(from);
      if (done != item.size)
        ok = false;
      item.data = hash;
      item.fork = Hash(item.rsrc.data(), item.rsrc.size());
      put(item.rsrc, at(item.rsrcStart));
    }

  put(catalog(), at(catalogStart));
  put(Tree({}, 7, extentsBlocks * blockSize / NodeSize, blockSize), at(0));

  Bytes bitmap(bitmapSectors * 512, 0);
  for (uint32_t i = 0; i < block; i++)
    bitmap[i / 8] |= 0x80 >> (i % 8);
  put(bitmap, 3 * 512);

  Bytes mdb(512, 0);
  uint32_t now = MacTime(time(NULL));
  mdb[0] = 'B';
  mdb[1] = 'D';
  Put32(&mdb[2], now);
  Put32(&mdb[6], now);
  Put16(&mdb[10], 0x0100);                      /* unmounted properly */
  Put16(&mdb[12], rootFiles);
  Put16(&mdb[14], 3);
  Put16(&mdb[18], blocks);
  Put32(&mdb[20], blockSize);
  Put32(&mdb[24], blockSize * 4);
  Put16(&mdb[28], firstBlock);
  Put32(&mdb[30], scan.nextID);
  Put16(&mdb[34], blocks - block);
  mdb[36] = top.name.size();
  std::copy(top.name.begin(), top.name.end(), mdb.begin() + 37);
  Put32(&mdb[74], extentsBlocks * blockSize);
  Put32(&mdb[78], catalogBlocks * blockSize);
  Put16(&mdb[82], rootFolders);
  Put32(&mdb[84], files);
  Put32(&mdb[88], folders);
  Put32(&mdb[130], extentsBlocks * blockSize);
  Put16(&mdb[134], 0);
  Put16(&mdb[136], extentsBlocks);
  Put32(&mdb[146], catalogBlocks * blockSize);
  Put16(&mdb[150], catalogStart);
  Put16(&mdb[152], catalogBlocks);
  put(mdb, 2 * 512);
  put(mdb, (off_t)(sectors - 2) * 512);
  ok = close(fd) == 0 && ok;

  string list = "folder " + Hex(root) + "\n";
  for (const Item &item : scan.items)
    {
      if (item.id == RootID)
        continue;
      char line[128];
      snprintf(line, sizeof(line), "%c %u %u %llu %llu %llu ",
               item.folder ? 'd' : 'f', item.id, item.parent,
               (unsigned long long)item.size, (unsigned long long)item.data,
               (unsigned long long)item.fork);
      list += line + Hex(item.name) + " " + Hex(item.path) + "\n";
    }
  ok = ok && Put(image + ".list",
                 Bytes(list.begin(), list.end()), true);
  if (!ok)
    {
      unlink(image.c_str());
      return -1;
    }
  return scan.left;
}

/* ---- Reading the volume back ---- */

struct Extent { uint32_t start, count; };

struct Volume
{
  int fd = -1;
  uint32_t blockSize = 0, blocks = 0;
  off_t first = 0;
  bool clean = false;
  /* By file number and fork: the extents past the first three, by where in
     the file they begin. */
  std::map<std::pair<uint32_t, int>, std::map<uint32_t, std::vector<Extent>>> more;

  ~Volume() { if (fd >= 0) close(fd); }

  bool Fork(uint32_t id, int kind, const uint8_t *record, uint64_t length,
            Bytes &out)
  {
    std::vector<Extent> extents;

    out.clear();
    if (length > ByteMax || length > (uint64_t)blocks * blockSize)
      return false;
    for (int i = 0; i < 3; i++)
      extents.push_back({ Get16(record + 4 * i), Get16(record + 4 * i + 2) });
    auto found = more.find({ id, kind });
    if (found != more.end())
      for (const auto &part : found->second)
        extents.insert(extents.end(), part.second.begin(), part.second.end());
    out.resize(length);
    uint64_t done = 0;
    for (const Extent &e : extents)
      {
        if (done >= length)
          break;
        if (e.count == 0 || e.start + e.count > blocks)
          continue;
        uint64_t n = std::min<uint64_t>((uint64_t)e.count * blockSize,
                                        length - done);
        if (pread(fd, &out[done], n, first + (off_t)e.start * blockSize)
            != (ssize_t)n)
          return false;
        done += n;
      }
    return done == length;
  }

  /* Calls "record" with the key and data of each leaf record of a tree. */
  template<typename F> bool Leaves(const Bytes &tree, F record)
  {
    if (tree.size() < NodeSize || Get16(&tree[32]) != NodeSize)
      return false;
    size_t total = tree.size() / NodeSize, seen = 0;
    uint32_t node = Get32(&tree[14 + 10]);
    while (node != 0)
      {
        if (node >= total || ++seen > total)
          return false;
        const uint8_t *n = &tree[node * NodeSize];
        unsigned count = Get16(n + 10);
        if (n[8] != 0xff || count > 100)
          return false;
        for (unsigned i = 0; i < count; i++)
          {
            unsigned from = Get16(n + NodeSize - 2 * (i + 1));
            unsigned to = Get16(n + NodeSize - 2 * (i + 2));
            if (from < 14 || to > NodeSize || from >= to)
              return false;
            unsigned key = (n[from] + 2) & ~1u;
            if (from + key > to)
              return false;
            if (n[from] != 0)
              record(n + from, n + from + key, to - from - key);
          }
        node = Get32(n);
      }
    return true;
  }
};

struct Found
{
  uint32_t parent;
  bool folder;
  string name;
  uint8_t record[102];
};

/* The catalog of the volume at "image", by number. */
bool ReadVolume(const string &image, Volume &v, std::map<uint32_t, Found> &items)
{
  uint8_t mdb[512];

  v.fd = open(image.c_str(), O_RDONLY);
  if (v.fd < 0 || pread(v.fd, mdb, 512, 1024) != 512 || mdb[0] != 'B'
      || mdb[1] != 'D')
    return false;
  v.blockSize = Get32(mdb + 20);
  v.blocks = Get16(mdb + 18);
  v.first = (off_t)Get16(mdb + 28) * 512;
  v.clean = (Get16(mdb + 10) & 0x0100) != 0;
  if (v.blockSize == 0 || v.blockSize % 512 != 0 || v.blockSize > (1 << 20))
    return false;

  Bytes tree;
  if (!v.Fork(3, 0, mdb + 134, Get32(mdb + 130), tree))
    return false;
  bool ok = v.Leaves(tree, [&](const uint8_t *key, const uint8_t *data, size_t n) {
    if (key[0] >= 7 && n >= 12)
      {
        auto &list = v.more[{ Get32(key + 2), key[1] ? 1 : 0 }][Get16(key + 6)];
        for (int i = 0; i < 3; i++)
          list.push_back({ Get16(data + 4 * i), Get16(data + 4 * i + 2) });
      }
  });
  if (!ok || !v.Fork(4, 0, mdb + 150, Get32(mdb + 146), tree))
    return false;
  return v.Leaves(tree, [&](const uint8_t *key, const uint8_t *data, size_t n) {
    bool folder = n >= 70 && data[0] == 1, file = n >= 102 && data[0] == 2;
    if (key[0] < 6 || key[6] > 31 || key[0] < 6 + key[6] || !(folder || file))
      return;
    Found f = {};
    f.parent = Get32(key + 2);
    f.folder = folder;
    f.name.assign(reinterpret_cast<const char *>(key + 7), key[6]);
    memcpy(f.record, data, folder ? 70 : 102);
    uint32_t id = Get32(data + (folder ? 6 : 20));
    if (id >= FirstID || (folder && id == RootID))
      items[id] = f;
  });
}

/* What the guest keeps on a volume for itself. */
bool Private(const Found &f)
{
  static const char *const Names[] = {
    "Desktop DB", "Desktop DF", "Desktop", "Temporary Items",
    "TheVolumeSettingsFolder", "TheFindByContentFolder", "Cleanup At Startup",
    "Move&Rename", "Icon\r", "OpenFolderListDF\r"
  };

  if (f.name.empty() || f.name[0] == '.' || f.name == "..")
    return true;
  for (const char *name : Names)
    if (Folded(f.name) == Folded(name)
        && (f.parent == RootID || name[strlen(name) - 1] == '\r'))
      return true;
  return false;
}

/* The path in the shared folder for the guest's item "id": where it was, when
   it was not moved.  false for what is not brought back, "trashed" when the
   guest threw it away. */
bool Target(uint32_t id, const std::map<uint32_t, Found> &items,
            const std::map<uint32_t, Item> &old, string &path, bool &trashed,
            int depth = 0)
{
  auto at = items.find(id);

  if (at == items.end() || depth > 64)
    return false;
  const Found &f = at->second;
  if (f.parent == RootID)
    {
      if (f.folder && Folded(f.name) == Folded("Trash"))
        {
          trashed = true;
          return false;
        }
      /* The guest's desktop of this volume counts as its top. */
      if (f.folder && Folded(f.name) == Folded("Desktop Folder"))
        {
          path = "";
          return true;
        }
    }
  if (Private(f))
    return false;
  string parent;
  if (f.parent != RootID
      && !Target(f.parent, items, old, parent, trashed, depth + 1))
    return false;
  auto before = old.find(id);
  bool same = before != old.end() && before->second.name == f.name
    && before->second.folder == f.folder;
  if (same && before->second.parent == f.parent)
    {
      path = Join(parent, Leaf(before->second.path));
      return true;
    }
  string name;
  if (same)
    name = Leaf(before->second.path);
  else
    {
      char host[256];
      BlueHostName(f.name.c_str(), host, sizeof(host));
      name = host;
      std::replace(name.begin(), name.end(), '/', ':');
    }
  path = Join(parent, name);
  return true;
}

/* A host file as it is now: its two hashes.  false when there is none. */
bool Now(const string &path, uint64_t &data, uint64_t &fork)
{
  struct stat st;
  Bytes bytes;

  if (lstat(path.c_str(), &st) != 0 || !S_ISREG(st.st_mode)
      || !ReadFile(path, bytes))
    return false;
  data = Hash(bytes.data(), bytes.size());
  Bytes rsrc = ResourceFork(path);
  fork = Hash(rsrc.data(), rsrc.size());
  return true;
}

struct CopyBack
{
  string root, trash;
  std::map<uint32_t, Item> old;         /* as the volume was made */
  BlueSharedResult *result;

  string Full(const string &path) { return Join(root, path); }

  /* Whether the folder a path goes into is, links followed, in the shared
     folder. */
  bool Inside(const string &full)
  {
    char real[PATH_MAX];
    return realpath(Folder(full).c_str(), real) != NULL
      && BlueUnder(real, root.c_str());
  }

  void Renamed(const string &from, const string &to)
  {
    for (auto &entry : old)
      if (BlueUnder(entry.second.path.c_str(), from.c_str()))
        entry.second.path = to + entry.second.path.substr(from.size());
  }

  bool Trash(const string &full)
  {
    mkdir(trash.c_str(), 0700);
    if (!Move(full, Free(Join(trash, Leaf(full)), "")))
      return false;
    result->removed++;
    return true;
  }

  void Info(const string &full, const Bytes &info)
  {
    if (Get32(info.data()) == 0 && Get32(info.data() + 4) == 0)
      return;
    if (setxattr(full.c_str(), FinfoAttribute, info.data(), info.size(), 0) == 0)
      unlink(Helper(full, ".finf").c_str());
    else
      {
        mkdir((Folder(full) + "/.finf").c_str(), 0777);
        Put(Helper(full, ".finf"), info, true);
      }
  }

  /* Puts the guest's file at the free path "full". */
  bool Add(const string &full, const Bytes &data, const Bytes &rsrc,
           const Bytes &info)
  {
    if (!Inside(full) || !Put(full, data, false) || !PutFork(full, rsrc))
      return false;
    Info(full, info);
    result->copied++;
    return true;
  }

  /* One file of the guest, "before" being what it was made from. */
  bool File(const Item *before, const string &path, const Bytes &data,
            const Bytes &rsrc, const Bytes &info)
  {
    uint64_t dataHash = Hash(data.data(), data.size());
    uint64_t forkHash = Hash(rsrc.data(), rsrc.size());
    uint64_t hostData, hostFork;
    string target = Full(path);

    if (before == NULL)
      {
        if (Now(target, hostData, hostFork) && hostData == dataHash
            && hostFork == forkHash)
          return true;
        if (!Exists(target))
          return Add(target, data, rsrc, info);
        result->conflicts++;
        return Add(Free(target, " (from Mac)"), data, rsrc, info);
      }

    string source = Full(before->path);
    bool changed = dataHash != before->data || forkHash != before->fork;
    bool moved = path != before->path;
    if (!changed && !moved)
      return true;
    bool there = Now(source, hostData, hostFork);
    bool untouched = there && hostData == before->data
      && hostFork == before->fork;

    if (changed && !(there && hostData == dataHash && hostFork == forkHash))
      {
        if (!untouched)
          {
            if (Now(target, hostData, hostFork) && hostData == dataHash
                && hostFork == forkHash)
              return true;
            if (Exists(source) || Exists(target))
              {
                result->conflicts++;
                return Add(Free(target, " (from Mac)"), data, rsrc, info);
              }
            return Add(target, data, rsrc, info);
          }
        if (!Inside(source) || !Put(source, data, true) || !PutFork(source, rsrc))
          return false;
        Info(source, info);
        result->copied++;
      }
    if (moved && Exists(source))
      {
        /* A file the host changed stays where the host has it. */
        if (!changed && !untouched)
          return true;
        if (Exists(target))
          target = Free(target, " (from Mac)");
        return Inside(target) && Move(source, target);
      }
    return true;
  }
};

bool Restore(const string &image, const string &trash, BlueSharedResult *result)
{
  Bytes list;
  CopyBack back;
  Volume volume;
  std::map<uint32_t, Found> items;

  if (!ReadFile(image + ".list", list))
    return false;
  back.trash = trash;
  back.result = result;
  list.push_back(0);
  char *save = NULL;
  for (char *line = strtok_r(reinterpret_cast<char *>(list.data()), "\n", &save);
       line != NULL; line = strtok_r(NULL, "\n", &save))
    {
      char kind, name[80], path[2 * PATH_MAX + 2];
      unsigned id, parent;
      unsigned long long size, data, fork;

      if (strncmp(line, "folder ", 7) == 0)
        back.root = Unhex(line + 7);
      else if (sscanf(line, "%c %u %u %llu %llu %llu %79s %8193s", &kind, &id,
                      &parent, &size, &data, &fork, name, path) == 8)
        {
          Item &item = back.old[id];
          item.id = id;
          item.parent = parent;
          item.folder = kind == 'd';
          item.size = size;
          item.data = data;
          item.fork = fork;
          item.name = Unhex(name);
          item.path = Unhex(path);
        }
    }
  struct stat st;
  if (back.root.empty() || back.root == "/" || stat(back.root.c_str(), &st) != 0
      || !S_ISDIR(st.st_mode) || !ReadVolume(image, volume, items))
    return false;

  /* What the guest saved in place of a file has a new number but the old
     place.  Not so for folders, whose items name them by number. */
  std::map<uint32_t, uint32_t> instead;
  for (const auto &entry : items)
    if (!entry.second.folder && !back.old.count(entry.first))
      for (const auto &was : back.old)
        if (!items.count(was.first) && was.second.parent == entry.second.parent
            && !was.second.folder
            && Folded(was.second.name) == Folded(entry.second.name))
          instead[entry.first] = was.first;
  for (const auto &pair : instead)
    {
      items[pair.second] = items[pair.first];
      items.erase(pair.first);
    }

  /* Folders first, the outer before the inner. */
  std::multimap<size_t, uint32_t> folders;
  std::set<uint32_t> kept, thrown;
  for (const auto &entry : items)
    {
      string path;
      bool trashed = false;

      if (Target(entry.first, items, back.old, path, trashed))
        {
          if (entry.second.folder && !path.empty())
            folders.insert({ std::count(path.begin(), path.end(), '/'),
                             entry.first });
        }
      else if (trashed)
        thrown.insert(entry.first);
      else
        kept.insert(entry.first);       /* the guest's own: leave alone */
    }
  for (const auto &entry : folders)
    {
      string path;
      bool trashed = false;
      auto before = back.old.find(entry.second);

      Target(entry.second, items, back.old, path, trashed);
      string target = back.Full(path);
      if (before != back.old.end() && before->second.path != path
          && back.Inside(target) && !Exists(target)
          && Exists(back.Full(before->second.path))
          && Move(back.Full(before->second.path), target))
        back.Renamed(before->second.path, path);
      if (!Exists(target) && (!back.Inside(target)
                              || mkdir(target.c_str(), 0777) != 0))
        result->failed++;
    }
  for (const auto &entry : items)
    {
      string path;
      bool trashed = false;
      const Found &f = entry.second;

      if (f.folder || !Target(entry.first, items, back.old, path, trashed))
        continue;
      Bytes data, rsrc, info(32);
      memcpy(&info[0], f.record + 4, 16);
      memcpy(&info[16], f.record + 56, 16);
      /* The number its extents are filed under. */
      uint32_t number = Get32(f.record + 20);
      auto before = back.old.find(entry.first);
      /* Invisible files that the guest made are its own. */
      if (before == back.old.end() && (Get16(&info[8]) & 0x4000))
        continue;
      if (!volume.Fork(number, 0, f.record + 74, Get32(f.record + 26), data)
          || !volume.Fork(number, 1, f.record + 86, Get32(f.record + 36),
                          rsrc)
          || !back.File(before == back.old.end() ? NULL : &before->second, path,
                        data, rsrc, info))
        result->failed++;
    }

  /* What is gone, deepest first.  A volume the guest still had mounted may
     not tell the truth about that. */
  if (!volume.clean || result->failed > 0)
    return result->failed == 0;
  std::vector<const Item *> gone;
  for (const auto &was : back.old)
    if (!items.count(was.first) || thrown.count(was.first))
      gone.push_back(&was.second);
  std::sort(gone.begin(), gone.end(), [](const Item *a, const Item *b) {
    return a->path.size() > b->path.size();
  });
  for (const Item *item : gone)
    {
      string full = back.Full(item->path);
      uint64_t data, fork;

      if (!back.Inside(full))
        continue;
      if (item->folder)
        {
          rmdir((full + "/.rsrc").c_str());
          rmdir((full + "/.finf").c_str());
          rmdir(full.c_str());          /* only when nothing is left in it */
        }
      else if (Now(full, data, fork) && data == item->data && fork == item->fork
               && !back.Trash(full))
        result->failed++;
    }
  return result->failed == 0;
}

} // namespace

int BlueSharedVolumeCreate(const char *folder, const char *image,
                           const char *name, long long spare)
{
  return Create(folder, image, name, spare);
}

int BlueSharedVolumeCopyBack(const char *image, const char *trash,
                             BlueSharedResult *result)
{
  BlueSharedResult counts = {};
  string list = string(image) + ".list";

  if (result == NULL)
    result = &counts;
  *result = counts;
  if (!Exists(list))
    return 1;
  if (Restore(image, trash, result))
    {
      unlink(list.c_str());
      unlink(image);
      return 1;
    }
  string aside = string(image) + "." + std::to_string(time(NULL)) + ".unsaved";
  rename(image, aside.c_str());
  rename(list.c_str(), (aside + ".list").c_str());
  return 0;
}
