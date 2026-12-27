/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* Built into every backend's emulator library. */

#include "BlueDisk.h"

#include <curl/curl.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <map>
#include <string>
#include <vector>

/* BLAKE2b (RFC 7693) with a 16 byte result and a salt, which is how the
   chunks are named. */

static const uint64_t Init[8] = {
  0x6a09e667f3bcc908ULL, 0xbb67ae8584caa73bULL, 0x3c6ef372fe94f82bULL,
  0xa54ff53a5f1d36f1ULL, 0x510e527fade682d1ULL, 0x9b05688c2b3e6c1fULL,
  0x1f83d9abfb41bd6bULL, 0x5be0cd19137e2179ULL };

static const uint8_t Sigma[10][16] = {
  { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 },
  { 14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3 },
  { 11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4 },
  { 7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8 },
  { 9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13 },
  { 2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9 },
  { 12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11 },
  { 13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10 },
  { 6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5 },
  { 10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0 } };

static uint64_t Little(const uint8_t *p)
{
  uint64_t v = 0;

  for (int i = 7; i >= 0; i--)
    {
      v = (v << 8) | p[i];
    }
  return v;
}

static void Mix(uint64_t *v, int a, int b, int c, int d, uint64_t x, uint64_t y)
{
#define ROTATE(n, by) (((n) >> (by)) | ((n) << (64 - (by))))
  v[a] += v[b] + x;
  v[d] = ROTATE(v[d] ^ v[a], 32);
  v[c] += v[d];
  v[b] = ROTATE(v[b] ^ v[c], 24);
  v[a] += v[b] + y;
  v[d] = ROTATE(v[d] ^ v[a], 16);
  v[c] += v[d];
  v[b] = ROTATE(v[b] ^ v[c], 63);
#undef ROTATE
}

static std::string Hash(const uint8_t *data, size_t length)
{
  uint64_t h[8];
  uint8_t salt[16] = { 'r', 'a', 'w' };

  memcpy(h, Init, sizeof(h));
  h[0] ^= 0x01010000 ^ 16;
  h[4] ^= Little(salt);
  h[5] ^= Little(salt + 8);

  size_t done = 0;
  do
    {
      uint8_t block[128] = { 0 };
      size_t n = std::min(length - done, sizeof(block));
      uint64_t m[16], v[16];

      memcpy(block, data + done, n);
      done += n;
      for (int i = 0; i < 16; i++)
        {
          m[i] = Little(block + 8 * i);
        }
      memcpy(v, h, sizeof(h));
      memcpy(v + 8, Init, sizeof(Init));
      v[12] ^= done;
      if (done == length)
        {
          v[14] = ~v[14];
        }
      for (int r = 0; r < 12; r++)
        {
          const uint8_t *s = Sigma[r % 10];

          Mix(v, 0, 4, 8, 12, m[s[0]], m[s[1]]);
          Mix(v, 1, 5, 9, 13, m[s[2]], m[s[3]]);
          Mix(v, 2, 6, 10, 14, m[s[4]], m[s[5]]);
          Mix(v, 3, 7, 11, 15, m[s[6]], m[s[7]]);
          Mix(v, 0, 5, 10, 15, m[s[8]], m[s[9]]);
          Mix(v, 1, 6, 11, 12, m[s[10]], m[s[11]]);
          Mix(v, 2, 7, 8, 13, m[s[12]], m[s[13]]);
          Mix(v, 3, 4, 9, 14, m[s[14]], m[s[15]]);
        }
      for (int i = 0; i < 8; i++)
        {
          h[i] ^= v[i] ^ v[i + 8];
        }
    }
  while (done < length);

  char text[33];
  for (int i = 0; i < 16; i++)
    {
      snprintf(text + 2 * i, 3, "%02x", (unsigned)(h[i / 8] >> (8 * (i % 8))) & 0xff);
    }
  return text;
}

/* What the cache's map says of a piece. */
enum { Absent = 0, Present = 1 };

struct BlueDisk
{
  bool chunks, pieces, writable;
  bool file;          /* a disk image on this computer, used in place */
  std::string url, cache;
  long long size, chunkSize, sector, offset, length;
  std::vector<std::string> hashes;
  int data, map;
  std::vector<char> present;
  CURL *curl;
};

struct Body
{
  std::vector<uint8_t> bytes;
  size_t limit;
};

static size_t Receive(char *p, size_t size, size_t count, void *into)
{
  Body *body = (Body *)into;
  size_t n = size * count;

  /* A server that sends the whole file for a range is not worth reading. */
  if (body->bytes.size() + n > body->limit)
    {
      return 0;
    }
  body->bytes.insert(body->bytes.end(), p, p + n);
  return n;
}

static bool Get(BlueDisk *d, const std::string &url, const char *range,
                Body *body, long expect)
{
  for (int attempt = 0; attempt < 6; attempt++)
    {
      long status = 0;

      body->bytes.clear();
      curl_easy_reset(d->curl);
      curl_easy_setopt(d->curl, CURLOPT_URL, url.c_str());
      curl_easy_setopt(d->curl, CURLOPT_USERAGENT, "Blue");
      curl_easy_setopt(d->curl, CURLOPT_FOLLOWLOCATION, 1L);
      curl_easy_setopt(d->curl, CURLOPT_PROTOCOLS_STR, "https");
      curl_easy_setopt(d->curl, CURLOPT_NOSIGNAL, 1L);
      curl_easy_setopt(d->curl, CURLOPT_CONNECTTIMEOUT, 10L);
      /* A server that says nothing is asked again soon: the guest waits for
         this piece, and a redirect may lead elsewhere the next time. */
      curl_easy_setopt(d->curl, CURLOPT_LOW_SPEED_LIMIT, 1024L);
      curl_easy_setopt(d->curl, CURLOPT_LOW_SPEED_TIME, 10L);
      curl_easy_setopt(d->curl, CURLOPT_TIMEOUT, 60L);
      curl_easy_setopt(d->curl, CURLOPT_WRITEFUNCTION, Receive);
      curl_easy_setopt(d->curl, CURLOPT_WRITEDATA, body);
      if (range != NULL)
        {
          curl_easy_setopt(d->curl, CURLOPT_RANGE, range);
        }
      else
        {
          curl_easy_setopt(d->curl, CURLOPT_ACCEPT_ENCODING, "");
        }
      CURLcode result = curl_easy_perform(d->curl);
      curl_easy_getinfo(d->curl, CURLINFO_RESPONSE_CODE, &status);
      if (result == CURLE_OK && status == expect)
        {
          return true;
        }
      fprintf(stderr, "Blue: %s: %s (status %ld)\n", url.c_str(),
              curl_easy_strerror(result), status);
      /* A piece that is gone does not come back.  For a chunked disk it means
         the disk has been built anew: say so to whoever inserts it next. */
      if (status == 404)
        {
          if (d->chunks)
            {
              close(open((d->cache + ".stale").c_str(), O_WRONLY | O_CREAT,
                         0600));
            }
          return false;
        }
      /* A server that is busy is given time. */
      if (status == 429 || status >= 500)
        {
          sleep(2 << (attempt < 3 ? attempt : 3));
        }
    }
  return false;
}

/* Whether the cache has the piece by now, perhaps from another process. */
static bool Cached(BlueDisk *d, long long index)
{
  char flag = Absent;

  if (pread(d->map, &flag, 1, index) == 1 && flag == Present)
    {
      d->present[index] = Present;
    }
  return d->present[index] == Present;
}

/* Writes a whole piece and marks it, unless the cache has it and "replace" is
   not set.  The map is locked so that a piece fetched late by one process
   never covers what another has written since. */
static bool Store(BlueDisk *d, long long index, const void *bytes,
                  size_t length, bool replace)
{
  char flag = Present;
  bool done = true;

  if (flock(d->map, LOCK_EX) != 0)
    {
      return false;
    }
  if (replace || !Cached(d, index))
    {
      done = (length == 0
              || pwrite(d->data, bytes, length, index * d->chunkSize)
                   == (ssize_t)length)
        && pwrite(d->map, &flag, 1, index) == 1;
      if (done)
        {
          d->present[index] = Present;
        }
    }
  flock(d->map, LOCK_UN);
  return done;
}

/* Puts piece "index" into the cache. */
static bool Fetch(BlueDisk *d, long long index)
{
  long long start = index * d->chunkSize;
  size_t length = (size_t)std::min(d->chunkSize, d->size - start);
  Body body;

  if (Cached(d, index))
    {
      return true;
    }
  if (d->chunks)
    {
      /* A missing or "-" line is a piece of zeros, which the file has. */
      if (index < (long long)d->hashes.size() && d->hashes[index] != "-")
        {
          const std::string &hash = d->hashes[index];

          body.limit = (size_t)d->chunkSize;
          if (!Get(d, d->url + "/" + hash + ".chunk", NULL, &body, 200)
              || Hash(body.bytes.data(), body.bytes.size()) != hash)
            {
              return false;
            }
        }
    }
  else if (d->pieces)
    {
      char name[96];

      snprintf(name, sizeof(name), "/%lld-%lld.chunk", start,
               start + (long long)length);
      body.limit = length + 1;
      if (!Get(d, d->url + name, NULL, &body, 200) || body.bytes.size() < length)
        {
          return false;
        }
    }
  else
    {
      char range[64];

      snprintf(range, sizeof(range), "%lld-%lld", start,
               start + (long long)length - 1);
      body.limit = length;
      if (!Get(d, d->url, range, &body, 206) || body.bytes.size() != length)
        {
          return false;
        }
    }
  return Store(d, index, body.bytes.data(),
               std::min(length, body.bytes.size()), false);
}

/* Reads or writes the source's bytes, fetching what is not there. */
static size_t Raw(BlueDisk *d, uint8_t *to, const uint8_t *from,
                  long long offset, size_t length)
{
  size_t done = 0;

  if (offset < 0 || offset >= d->size)
    {
      return 0;
    }
  length = (size_t)std::min((long long)length, d->size - offset);
  if (d->file)
    {
      ssize_t n = from != NULL ? pwrite(d->data, from, length, offset)
                               : pread(d->data, to, length, offset);
      return n > 0 ? (size_t)n : 0;
    }
  while (done < length)
    {
      long long at = offset + done;
      long long index = at / d->chunkSize;
      size_t n = (size_t)std::min((long long)(length - done),
                                  (index + 1) * d->chunkSize - at);
      bool whole = from != NULL && at == index * d->chunkSize
        && (long long)n == std::min(d->chunkSize, d->size - at);

      if (d->present[index] == Absent)
        {
          /* A piece written whole need not be fetched first. */
          if (whole)
            {
              if (!Store(d, index, from + done, n, true))
                {
                  break;
                }
              done += n;
              continue;
            }
          if (!Fetch(d, index))
            {
              break;
            }
        }
      ssize_t got = from != NULL ? pwrite(d->data, from + done, n, at)
                                 : pread(d->data, to + done, n, at);
      if (got != (ssize_t)n)
        {
          break;
        }
      done += n;
    }
  return done;
}

/* A disk image on this computer: no server and no cache.  "url" is its path.
   It is only ever written when the description says so, and while it may be
   written no one else gets it: two guests writing one volume would ruin it. */
static BlueDisk *OpenFile(std::map<std::string, std::string> &keys)
{
  BlueDisk *d = new BlueDisk;
  struct stat st;

  d->chunks = d->pieces = false;
  d->file = true;
  d->sector = atoll(keys["sector"].c_str());
  d->writable = keys["writable"] == "1" && d->sector != 2352;
  d->offset = atoll(keys["offset"].c_str());
  d->chunkSize = 0;
  d->curl = NULL;
  d->map = -1;
  d->data = open(keys["url"].c_str(),
                 (d->writable ? O_RDWR : O_RDONLY) | O_CLOEXEC);
  /* The lock is given back when the file is closed.  A file system that has no
     locks is used without one. */
  if (d->data < 0 || fstat(d->data, &st) != 0 || !S_ISREG(st.st_mode)
      || (flock(d->data, (d->writable ? LOCK_EX : LOCK_SH) | LOCK_NB) != 0
          && errno == EWOULDBLOCK))
    {
      BlueDiskClose(d);
      return NULL;
    }
  d->size = st.st_size;

  long long data = d->sector == 2352 ? d->size / 2352 * 2048 : d->size;
  d->length = keys.count("length") ? atoll(keys["length"].c_str())
                                   : data - d->offset;
  if (d->offset < 0 || d->length <= 0 || d->length > data - d->offset)
    {
      BlueDiskClose(d);
      return NULL;
    }
  return d;
}

BlueDisk *BlueDiskOpen(const char *description)
{
  std::map<std::string, std::string> keys;
  char line[4096];
  FILE *f = fopen(description, "r");

  if (f == NULL)
    {
      return NULL;
    }
  while (fgets(line, sizeof(line), f) != NULL)
    {
      line[strcspn(line, "\n")] = 0;
      char *space = strchr(line, ' ');
      if (space != NULL)
        {
          *space = 0;
          keys[line] = space + 1;
        }
    }
  fclose(f);

  if (keys["kind"] == "file")
    {
      return OpenFile(keys);
    }

  static bool ready = false;
  if (!ready)
    {
      curl_global_init(CURL_GLOBAL_DEFAULT);
      ready = true;
    }

  BlueDisk *d = new BlueDisk;
  d->file = false;
  d->chunks = keys["kind"] == "chunks";
  d->pieces = keys["kind"] == "pieces";
  d->writable = keys["writable"] == "1";
  d->url = keys["url"];
  d->cache = keys["cache"];
  d->size = atoll(keys["size"].c_str());
  d->chunkSize = atoll(keys["chunksize"].c_str());
  d->sector = atoll(keys["sector"].c_str());
  d->offset = atoll(keys["offset"].c_str());
  d->data = d->map = -1;
  d->curl = curl_easy_init();

  long long data = d->sector == 2352 ? d->size / 2352 * 2048 : d->size;
  d->length = keys.count("length") ? atoll(keys["length"].c_str())
                                   : data - d->offset;

  if (d->size <= 0 || d->chunkSize <= 0 || d->url.empty() || d->curl == NULL
      || d->offset < 0 || d->length <= 0 || d->offset + d->length > data)
    {
      BlueDiskClose(d);
      return NULL;
    }
  if (d->chunks)
    {
      f = fopen(keys["manifest"].c_str(), "r");
      if (f == NULL)
        {
          BlueDiskClose(d);
          return NULL;
        }
      while (fgets(line, sizeof(line), f) != NULL)
        {
          line[strcspn(line, "\n")] = 0;
          d->hashes.push_back(line);
        }
      fclose(f);
    }

  std::string cache = keys["cache"];
  size_t pieces = (size_t)((d->size + d->chunkSize - 1) / d->chunkSize);
  d->data = open((cache + ".data").c_str(), O_RDWR | O_CREAT, 0600);
  d->map = open((cache + ".map").c_str(), O_RDWR | O_CREAT, 0600);
  d->present.assign(pieces, Absent);
  struct stat st;
  if (d->data < 0 || d->map < 0 || fstat(d->data, &st) != 0
      || (st.st_size < d->size && ftruncate(d->data, d->size) != 0)
      || pread(d->map, d->present.data(), pieces, 0) < 0)
    {
      BlueDiskClose(d);
      return NULL;
    }
  return d;
}

void BlueDiskClose(BlueDisk *d)
{
  if (d->data >= 0)
    {
      close(d->data);
    }
  if (d->map >= 0)
    {
      close(d->map);
    }
  if (d->curl != NULL)
    {
      curl_easy_cleanup(d->curl);
    }
  delete d;
}

long long BlueDiskSize(BlueDisk *d)
{
  return d->length;
}

int BlueDiskWritable(BlueDisk *d)
{
  return d->writable && d->sector != 2352;
}

size_t BlueDiskRead(BlueDisk *d, void *to, long long offset, size_t length)
{
  uint8_t *out = (uint8_t *)to;

  if (offset < 0 || offset >= d->length)
    {
      return 0;
    }
  length = (size_t)std::min((long long)length, d->length - offset);
  offset += d->offset;
  if (d->sector != 2352)
    {
      return Raw(d, out, NULL, offset, length);
    }

  /* 2048 bytes of data follow 16 of header in each raw sector. */
  size_t done = 0;
  while (done < length)
    {
      long long at = offset + done;
      size_t within = (size_t)(at % 2048);
      size_t n = std::min(length - done, 2048 - within);

      if (Raw(d, out + done, NULL, at / 2048 * 2352 + 16 + within, n) != n)
        {
          break;
        }
      done += n;
    }
  return done;
}

size_t BlueDiskWrite(BlueDisk *d, const void *from, long long offset,
                     size_t length)
{
  if (!BlueDiskWritable(d) || offset < 0 || offset >= d->length)
    {
      return 0;
    }
  length = (size_t)std::min((long long)length, d->length - offset);
  return Raw(d, NULL, (const uint8_t *)from, d->offset + offset, length);
}

long long BlueDiskPieces(BlueDisk *d)
{
  return (long long)d->present.size();
}

int BlueDiskFetch(BlueDisk *d, long long piece)
{
  return piece >= 0 && piece < BlueDiskPieces(d)
    && (d->present[piece] == Present || Fetch(d, piece));
}

void BlueDiskReuse(BlueDisk *d, const char *cache)
{
  std::string from = cache;
  int data = open((from + ".data").c_str(), O_RDONLY);
  int map = open((from + ".map").c_str(), O_RDONLY);
  std::vector<uint8_t> bytes((size_t)d->chunkSize);

  for (long long i = 0; d->chunks && data >= 0 && map >= 0
         && i < BlueDiskPieces(d) && i < (long long)d->hashes.size(); i++)
    {
      size_t length = (size_t)std::min(d->chunkSize, d->size - i * d->chunkSize);
      char flag = Absent;

      /* The hash also tells a piece the guest has written to. */
      if (d->present[i] == Absent && pread(map, &flag, 1, i) == 1
          && flag == Present
          && pread(data, bytes.data(), length, i * d->chunkSize)
               == (ssize_t)length
          && Hash(bytes.data(), length) == d->hashes[i])
        {
          Store(d, i, bytes.data(), length, false);
        }
    }
  if (data >= 0)
    {
      close(data);
    }
  if (map >= 0)
    {
      close(map);
    }
}
