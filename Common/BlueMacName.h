/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the environment calls a host file, and back.  Host names are UTF-8,
 * the guest's are MacRoman and at most 31 bytes.  Both Blue and the
 * emulators' extfs name files with this, so they agree.
 *
 * A name that loses something on the way, a character MacRoman has not got
 * or an end that does not fit, ends in "#" and four hex digits of the whole
 * host name, so that no two files look alike and each can be found again.
 */

#ifndef BLUE_MAC_NAME_H
#define BLUE_MAC_NAME_H

#include <dirent.h>
#include <stdio.h>
#include <string.h>

enum { BlueMacNameSize = 32 };          /* 31 bytes and the NUL */

static const unsigned short BlueMacRoman[128] = {
  0x00C4, 0x00C5, 0x00C7, 0x00C9, 0x00D1, 0x00D6, 0x00DC, 0x00E1,
  0x00E0, 0x00E2, 0x00E4, 0x00E3, 0x00E5, 0x00E7, 0x00E9, 0x00E8,
  0x00EA, 0x00EB, 0x00ED, 0x00EC, 0x00EE, 0x00EF, 0x00F1, 0x00F3,
  0x00F2, 0x00F4, 0x00F6, 0x00F5, 0x00FA, 0x00F9, 0x00FB, 0x00FC,
  0x2020, 0x00B0, 0x00A2, 0x00A3, 0x00A7, 0x2022, 0x00B6, 0x00DF,
  0x00AE, 0x00A9, 0x2122, 0x00B4, 0x00A8, 0x2260, 0x00C6, 0x00D8,
  0x221E, 0x00B1, 0x2264, 0x2265, 0x00A5, 0x00B5, 0x2202, 0x2211,
  0x220F, 0x03C0, 0x222B, 0x00AA, 0x00BA, 0x03A9, 0x00E6, 0x00F8,
  0x00BF, 0x00A1, 0x00AC, 0x221A, 0x0192, 0x2248, 0x2206, 0x00AB,
  0x00BB, 0x2026, 0x00A0, 0x00C0, 0x00C3, 0x00D5, 0x0152, 0x0153,
  0x2013, 0x2014, 0x201C, 0x201D, 0x2018, 0x2019, 0x00F7, 0x25CA,
  0x00FF, 0x0178, 0x2044, 0x20AC, 0x2039, 0x203A, 0xFB01, 0xFB02,
  0x2021, 0x00B7, 0x201A, 0x201E, 0x2030, 0x00C2, 0x00CA, 0x00C1,
  0x00CB, 0x00C8, 0x00CD, 0x00CE, 0x00CF, 0x00CC, 0x00D3, 0x00D4,
  0xF8FF, 0x00D2, 0x00DA, 0x00DB, 0x00D9, 0x0131, 0x02C6, 0x02DC,
  0x00AF, 0x02D8, 0x02D9, 0x02DA, 0x00B8, 0x02DD, 0x02DB, 0x02C7
};

/* A letter and a combining mark, and the one character they make. */
static const unsigned short BlueMacPairs[][3] = {
  {0x41, 0x0308, 0x00C4}, {0x41, 0x030A, 0x00C5}, {0x43, 0x0327, 0x00C7},
  {0x45, 0x0301, 0x00C9}, {0x4E, 0x0303, 0x00D1}, {0x4F, 0x0308, 0x00D6},
  {0x55, 0x0308, 0x00DC}, {0x61, 0x0301, 0x00E1}, {0x61, 0x0300, 0x00E0},
  {0x61, 0x0302, 0x00E2}, {0x61, 0x0308, 0x00E4}, {0x61, 0x0303, 0x00E3},
  {0x61, 0x030A, 0x00E5}, {0x63, 0x0327, 0x00E7}, {0x65, 0x0301, 0x00E9},
  {0x65, 0x0300, 0x00E8}, {0x65, 0x0302, 0x00EA}, {0x65, 0x0308, 0x00EB},
  {0x69, 0x0301, 0x00ED}, {0x69, 0x0300, 0x00EC}, {0x69, 0x0302, 0x00EE},
  {0x69, 0x0308, 0x00EF}, {0x6E, 0x0303, 0x00F1}, {0x6F, 0x0301, 0x00F3},
  {0x6F, 0x0300, 0x00F2}, {0x6F, 0x0302, 0x00F4}, {0x6F, 0x0308, 0x00F6},
  {0x6F, 0x0303, 0x00F5}, {0x75, 0x0301, 0x00FA}, {0x75, 0x0300, 0x00F9},
  {0x75, 0x0302, 0x00FB}, {0x75, 0x0308, 0x00FC}, {0x3D, 0x0338, 0x2260},
  {0x41, 0x0300, 0x00C0}, {0x41, 0x0303, 0x00C3}, {0x4F, 0x0303, 0x00D5},
  {0x79, 0x0308, 0x00FF}, {0x59, 0x0308, 0x0178}, {0x41, 0x0302, 0x00C2},
  {0x45, 0x0302, 0x00CA}, {0x41, 0x0301, 0x00C1}, {0x45, 0x0308, 0x00CB},
  {0x45, 0x0300, 0x00C8}, {0x49, 0x0301, 0x00CD}, {0x49, 0x0302, 0x00CE},
  {0x49, 0x0308, 0x00CF}, {0x49, 0x0300, 0x00CC}, {0x4F, 0x0301, 0x00D3},
  {0x4F, 0x0302, 0x00D4}, {0x4F, 0x0300, 0x00D2}, {0x55, 0x0301, 0x00DA},
  {0x55, 0x0302, 0x00DB}, {0x55, 0x0300, 0x00D9}
};

/* The next character of a UTF-8 string, -1 when it is not UTF-8. */
static inline long BlueNextChar(const unsigned char **s)
{
  const unsigned char *p = *s;
  long c = *p++;
  int more = c < 0x80 ? 0 : c >= 0xf8 ? -1 : c >= 0xf0 ? 3 : c >= 0xe0 ? 2
    : c >= 0xc2 ? 1 : -1;

  if (more < 0)
    return -1;
  if (more > 0)
    c &= 0x3f >> more;
  while (more-- > 0)
    {
      if ((*p & 0xc0) != 0x80)
        return -1;
      c = (c << 6) | (*p++ & 0x3f);
    }
  *s = p;
  return c;
}

/* The guest's name for the host name "host".  A name that is not UTF-8 is
   one the guest gave before names were converted, and stays as it is. */
static inline void BlueMacName(const char *host, char out[BlueMacNameSize])
{
  unsigned char mac[1024];
  const unsigned char *p = (const unsigned char *)host;
  size_t n = 0;
  int lossy = 0, utf8 = 1;
  unsigned hash = 2166136261u;

  for (const unsigned char *h = p; *h != 0; h++)
    hash = (hash ^ *h) * 16777619u;
  while (*p != 0 && n < sizeof(mac) - 1)
    {
      long c = BlueNextChar(&p);

      if (c < 0)
        {
          utf8 = 0;
          break;
        }
      /* A combining mark joins the letter before it, as in names from
         systems that store them apart. */
      if (c >= 0x300 && c < 0x370 && n > 0)
        {
          unsigned base = mac[n - 1];
          size_t i, pairs = sizeof(BlueMacPairs) / sizeof(BlueMacPairs[0]);

          for (i = 0; i < pairs; i++)
            if (BlueMacPairs[i][0] == base && BlueMacPairs[i][1] == c)
              break;
          if (i < pairs)
            {
              c = BlueMacPairs[i][2];
              n--;
            }
        }
      if (c >= 32 && c < 127)
        mac[n++] = (unsigned char)c;
      else
        {
          int i;

          for (i = 0; i < 128 && BlueMacRoman[i] != c; i++)
            ;
          if (i == 128)
            lossy = 1;
          mac[n++] = i < 128 ? (unsigned char)(128 + i) : '_';
        }
    }
  if (!utf8)
    {
      n = strlen(host);
      if (n > sizeof(mac) - 1)
        n = sizeof(mac) - 1;
      memcpy(mac, host, n);
      lossy = 0;
    }
  mac[n] = 0;

  if (!lossy && n < BlueMacNameSize)
    {
      memcpy(out, mac, n + 1);
      return;
    }

  /* The extension stays, so that the type can still be told. */
  const char *dot = strrchr((const char *)mac, '.');
  size_t extension = dot != NULL && dot != (const char *)mac
    && strlen(dot) <= 6 && strchr(dot, ' ') == NULL ? strlen(dot) : 0;
  size_t stem = n - extension, room = BlueMacNameSize - 1 - 5 - extension;

  snprintf(out, BlueMacNameSize, "%.*s#%04X%s", (int)(stem < room ? stem : room),
           (const char *)mac, (hash ^ (hash >> 16)) & 0xffff,
           (const char *)mac + n - extension);
}

/* The host's spelling of a name the guest made up. */
static inline void BlueHostName(const char *mac, char *out, size_t size)
{
  size_t n = 0;

  for (; *mac != 0 && n + 4 < size; mac++)
    {
      unsigned c = (unsigned char)*mac;

      if (c >= 128)
        c = BlueMacRoman[c - 128];
      if (c < 0x80)
        out[n++] = c;
      else if (c < 0x800)
        {
          out[n++] = 0xc0 | (c >> 6);
          out[n++] = 0x80 | (c & 0x3f);
        }
      else
        {
          out[n++] = 0xe0 | (c >> 12);
          out[n++] = 0x80 | ((c >> 6) & 0x3f);
          out[n++] = 0x80 | (c & 0x3f);
        }
    }
  out[n] = 0;
}

/* The name of the item in the folder "folder" that the guest calls "mac",
   copied to "out".  0 when there is none. */
static inline int BlueFindHostName(const char *folder, const char *mac,
                                   char *out, size_t size)
{
  DIR *d = opendir(folder);
  struct dirent *entry;
  int found = 0;

  if (d == NULL)
    return 0;
  while (!found && (entry = readdir(d)) != NULL)
    {
      char name[BlueMacNameSize];

      if (entry->d_name[0] == '.')
        continue;
      BlueMacName(entry->d_name, name);
      if (strcmp(name, mac) == 0)
        {
          snprintf(out, size, "%s", entry->d_name);
          found = 1;
        }
    }
  closedir(d);
  return found;
}

#endif
