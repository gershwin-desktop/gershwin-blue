/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BlueTyping.h"

#import <Foundation/Foundation.h>

/* The US layout by key code: each row's characters, plain and with Shift. */
static const struct { int code; char plain, shifted; } keys[] = {
  { 0x32, '`', '~' }, { 0x12, '1', '!' }, { 0x13, '2', '@' },
  { 0x14, '3', '#' }, { 0x15, '4', '$' }, { 0x17, '5', '%' },
  { 0x16, '6', '^' }, { 0x1a, '7', '&' }, { 0x1c, '8', '*' },
  { 0x19, '9', '(' }, { 0x1d, '0', ')' }, { 0x1b, '-', '_' },
  { 0x18, '=', '+' }, { 0x0c, 'q', 'Q' }, { 0x0d, 'w', 'W' },
  { 0x0e, 'e', 'E' }, { 0x0f, 'r', 'R' }, { 0x11, 't', 'T' },
  { 0x10, 'y', 'Y' }, { 0x20, 'u', 'U' }, { 0x22, 'i', 'I' },
  { 0x1f, 'o', 'O' }, { 0x23, 'p', 'P' }, { 0x21, '[', '{' },
  { 0x1e, ']', '}' }, { 0x2a, '\\', '|' }, { 0x00, 'a', 'A' },
  { 0x01, 's', 'S' }, { 0x02, 'd', 'D' }, { 0x03, 'f', 'F' },
  { 0x05, 'g', 'G' }, { 0x04, 'h', 'H' }, { 0x26, 'j', 'J' },
  { 0x28, 'k', 'K' }, { 0x25, 'l', 'L' }, { 0x29, ';', ':' },
  { 0x27, '\'', '"' }, { 0x06, 'z', 'Z' }, { 0x07, 'x', 'X' },
  { 0x08, 'c', 'C' }, { 0x09, 'v', 'V' }, { 0x0b, 'b', 'B' },
  { 0x2d, 'n', 'N' }, { 0x2e, 'm', 'M' }, { 0x2b, ',', '<' },
  { 0x2f, '.', '>' }, { 0x2c, '/', '?' }, { 0x31, ' ', ' ' },
};

/* What Option, and Option with Shift, type: the character on the key named by
   its plain character. */
static const struct { uint32_t c; char key; bool shift; } options[] = {
  { 0x00df, 's' }, { 0x20ac, '2', true }, { 0x00a3, '3' }, { 0x00a7, '6' },
  { 0x00b5, 'm' }, { 0x00b0, '8', true }, { 0x00e7, 'c' },
  { 0x00c7, 'c', true }, { 0x00f8, 'o' }, { 0x00d8, 'o', true },
  { 0x00e5, 'a' }, { 0x00c5, 'a', true }, { 0x00e6, '\'' },
  { 0x00c6, '\'', true }, { 0x0153, 'q' }, { 0x0152, 'q', true },
  { 0x00bf, '/', true }, { 0x00a1, '1' }, { 0x00ab, '\\' },
  { 0x00bb, '\\', true }, { 0x00a2, '4' }, { 0x00a5, 'y' },
  { 0x00a9, 'g' }, { 0x00ae, 'r' }, { 0x2122, '2' }, { 0x2022, '8' },
  { 0x2013, '-' }, { 0x2014, '-', true }, { 0x2026, ';' },
  { 0x201c, '[' }, { 0x201d, '[', true }, { 0x2018, ']' },
  { 0x2019, ']', true }, { 0x2264, ',' }, { 0x2265, '.' },
  { 0x00f7, '/' }, { 0x00b1, '=', true }, { 0x00b6, '7' },
  { 0x00aa, '9' }, { 0x00ba, '0' }, { 0x03a9, 'z' }, { 0x03c0, 'p' },
  { 0x2202, 'd' }, { 0x0192, 'f' }, { 0x2211, 'w' }, { 0x2020, 't' },
  { 0x00ac, 'l' }, { 0x221a, 'v' }, { 0x222b, 'b' }, { 0x2248, 'x' },
  { 0x2206, 'j' },
};

/* The accents typed with Option before a letter, and the letters they go on. */
static const struct { unichar mark; char key; const char *letters; } accents[] = {
  { 0x0300, '`', "aeiouAEIOU" }, { 0x0301, 'e', "aeiouAEIOU" },
  { 0x0302, 'i', "aeiouAEIOU" }, { 0x0303, 'n', "anoANO" },
  { 0x0308, 'u', "aeiouyAEIOUY" },
};

#define COUNT(a) (sizeof(a) / sizeof((a)[0]))

static bool Key(uint32_t c, BlueStroke *stroke)
{
  for (unsigned i = 0; i < COUNT(keys); i++)
    {
      if (c == (uint32_t)keys[i].plain || c == (uint32_t)keys[i].shifted)
        {
          stroke->code = keys[i].code;
          stroke->shift = c != (uint32_t)keys[i].plain;
          return true;
        }
    }
  return false;
}

bool BlueStrokeFor(uint32_t c, BlueStroke *stroke)
{
  *stroke = (BlueStroke){ -1, 0, false, false };
  if (c < 0x80)
    {
      return Key(c, stroke);
    }
  for (unsigned i = 0; i < COUNT(options); i++)
    {
      if (options[i].c == c && Key(options[i].key, stroke))
        {
          stroke->shift = options[i].shift;
          stroke->option = true;
          return true;
        }
    }
  if (c > 0xffff)
    {
      return false;
    }
  unichar u = c;
  NSString *parts = [[NSString stringWithCharacters: &u length: 1]
                      decomposedStringWithCanonicalMapping];

  if ([parts length] != 2)
    {
      return false;
    }
  unichar letter = [parts characterAtIndex: 0];

  for (unsigned i = 0; i < COUNT(accents); i++)
    {
      BlueStroke dead;

      if (accents[i].mark == [parts characterAtIndex: 1] && letter < 0x80
          && strchr(accents[i].letters, letter) && Key(accents[i].key, &dead)
          && Key(letter, stroke))
        {
          stroke->dead = dead.code;
          return true;
        }
    }
  return false;
}
