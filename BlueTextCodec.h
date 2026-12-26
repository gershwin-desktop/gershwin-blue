/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Plain text as the host writes it, UTF-8 with LF line ends, and as the
 * guest does, MacRoman with CR.  A text is only converted when converting it
 * back gives the very same bytes, so that nothing the user did not edit is
 * changed by being opened and saved in the guest.
 */

#ifndef BLUE_TEXT_CODEC_H
#define BLUE_TEXT_CODEC_H

#include <stdlib.h>
#include <string.h>

#include "Common/BlueMacName.h"

typedef enum {
  BlueTextSame,           /* reads the same on both sides as it is */
  BlueTextConverted,      /* "out" holds the guest's form of it */
  BlueTextLacking,        /* host text with characters the guest lacks */
  BlueTextOther           /* not host text: left as it is */
} BlueTextKind;

/* The guest's form of the host file "in".  "out" has room for "n" bytes and
   "bom" is set when it starts with a byte order mark, which the guest does
   not get. */
static inline BlueTextKind BlueTextToGuest(const unsigned char *in, size_t n,
                                           unsigned char *out, size_t *size,
                                           int *bom)
{
  size_t i = 0, o = 0;
  int needed = 0, lacking = 0;

  *bom = n >= 3 && memcmp(in, "\xef\xbb\xbf", 3) == 0;
  if (*bom)
    i = 3;
  while (i < n)
    {
      unsigned char c = in[i];
      const unsigned char *p = in + i;
      unsigned char next[5] = { 0 };
      long code;

      /* A CR or a NUL says this is not the host's text. */
      if (c == 0 || c == '\r')
        return BlueTextOther;
      if (c < 0x80)
        {
          needed |= c == '\n';
          out[o++] = c == '\n' ? '\r' : c;
          i++;
          continue;
        }
      memcpy(next, p, n - i < 4 ? n - i : 4);
      p = next;
      code = BlueNextChar(&p);
      /* Overlong forms and surrogates would not come back as they were. */
      if (code < 0x80 || (code >= 0xd800 && code < 0xe000) || code > 0x10ffff
          || (p - next == 3 && code < 0x800)
          || (p - next == 4 && code < 0x10000))
        return BlueTextOther;
      i += p - next;
      needed = 1;
      int k;
      for (k = 0; k < 128 && BlueMacRoman[k] != code; k++)
        ;
      if (k == 128)
        lacking = 1;
      else
        out[o++] = 128 + k;
    }
  *size = o;
  if (lacking)
    return BlueTextLacking;
  return needed ? BlueTextConverted : BlueTextSame;
}

/* The host's form of what the guest saved.  "out" has room for 3 * n + 3
   bytes; the number used is returned. */
static inline size_t BlueTextFromGuest(const unsigned char *in, size_t n,
                                       int bom, unsigned char *out)
{
  size_t o = 0;

  if (bom)
    {
      memcpy(out, "\xef\xbb\xbf", 3);
      o = 3;
    }
  for (size_t i = 0; i < n; i++)
    {
      unsigned c = in[i];

      if (c == '\r')
        c = '\n';
      else if (c >= 128)
        c = BlueMacRoman[c - 128];
      if (c < 0x80)
        out[o++] = c;
      else if (c < 0x800)
        {
          out[o++] = 0xc0 | (c >> 6);
          out[o++] = 0x80 | (c & 0x3f);
        }
      else
        {
          out[o++] = 0xe0 | (c >> 12);
          out[o++] = 0x80 | ((c >> 6) & 0x3f);
          out[o++] = 0x80 | (c & 0x3f);
        }
    }
  return o;
}

#endif
