/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * The guest's windows, read from its memory.
 *
 * Up to System 6 the Window Manager keeps its windows in one list, front to
 * back, starting at the low memory global WindowList.  These systems use 24
 * bit addresses: the top byte of a handle or master pointer holds flags.
 *
 * Every address taken from the guest is checked before it is followed.
 */

#include <stdio.h>
#include <string.h>
#include <algorithm>
#include <iterator>
#include <map>
#include <string>
#include <vector>

#include "windows.h"

/* Low memory. */
enum { CurApName = 0x0910, WindowList = 0x09d6, MBarHeight = 0x0baa, MBSaveLoc = 0x0b5c };
/* A window record. */
enum { Visible = 0x6e, Hilited = 0x6f, StrucRgn = 0x72, ContRgn = 0x76,
       Title = 0x86, Next = 0x90 };
enum { MaxWindows = 128, MaxMenus = 8, MaxRegion = 16384 };

struct Rect16 { int top, left, bottom, right; };

struct GuestWindow
{
  uint32_t address;
  bool hilited;
  Rect16 bounds;
  int contentTop;
  std::string title;
  std::vector<uint8_t> region;
};

static uint32_t peek(uint32_t a, int n)
{
  uint8_t p[4] = { 0 };
  uint32_t v = 0;

  if (!BlueGuestRead(a, p, n))
    return 0;
  for (int i = 0; i < n; i++)
    v = (v << 8) | p[i];
  return v;
}

static uint32_t pointer(uint32_t a) { return peek(a, 4) & 0x00ffffff; }
static uint32_t deref(uint32_t a) { const uint32_t h = pointer(a); return h ? pointer(h) : 0; }
static int word(const std::vector<uint8_t> &r, size_t at) { return (int16_t)((r[at] << 8) | r[at + 1]); }

/* The region a handle field leads to. */
static bool read_region(uint32_t field, std::vector<uint8_t> &out)
{
  const uint32_t p = deref(field);
  const uint32_t size = p ? peek(p, 2) : 0;

  if (size < 10 || size > MaxRegion)
    return false;
  out.resize(size);
  return BlueGuestRead(p, &out[0], size);
}

/*
 * A QuickDraw region: its size, its bounds and, unless it is just the
 * bounds, lines of "y x x ... 32767", each x turning that column over (in or
 * out) from line y on; a last 32767 ends it.  Calls span(y, x0, x1) for
 * every run of pixels inside.
 */
template <class Span> static void walk_region(const std::vector<uint8_t> &r, Span span)
{
  const int top = word(r, 2), left = word(r, 4), bottom = word(r, 6), right = word(r, 8);

  if (r.size() <= 10) {
    for (int y = top; y < bottom; y++)
      span(y, left, right);
    return;
  }
  std::vector<int> edges, merged;
  size_t at = 10;
  int y = top;

  while (at + 2 <= r.size()) {
    const int next = word(r, at);
    at += 2;
    const int to = next == 32767 ? bottom : std::min(next, bottom);
    for (; y < to; y++)
      for (size_t i = 0; i + 1 < edges.size(); i += 2)
        span(y, edges[i], edges[i + 1]);
    if (next == 32767)
      break;
    std::vector<int> turns;
    while (at + 2 <= r.size() && word(r, at) != 32767) {
      turns.push_back(word(r, at));
      at += 2;
    }
    at += 2;
    merged.clear();
    std::set_symmetric_difference(edges.begin(), edges.end(), turns.begin(), turns.end(),
                                  std::back_inserter(merged));
    edges.swap(merged);
    y = next;
  }
}

static bool read_window(uint32_t record, GuestWindow &w)
{
  if (!read_region(record + StrucRgn, w.region))
    return false;
  w.address = record;
  w.hilited = peek(record + Hilited, 1) != 0;
  w.bounds.top = word(w.region, 2);
  w.bounds.left = word(w.region, 4);
  w.bounds.bottom = word(w.region, 6);
  w.bounds.right = word(w.region, 8);
  if (w.bounds.bottom <= w.bounds.top || w.bounds.right <= w.bounds.left)
    return false;

  const uint32_t content = deref(record + ContRgn);
  const int top = content ? (int16_t)peek(content + 2, 2) : w.bounds.top;
  w.contentTop = top >= w.bounds.top && top <= w.bounds.bottom ? top : w.bounds.top;

  const uint32_t title = deref(record + Title);
  uint8_t text[256];
  const unsigned n = title ? peek(title, 1) : 0;
  w.title.clear();
  if (n > 0 && BlueGuestRead(title + 1, text, n))
    w.title.assign((const char *)text, n);
  return true;
}

/*
 * Under MultiFinder each program has its own list, and WindowList holds that
 * of whichever program is running just now: the one in front, or one behind
 * it given time, as the Finder is several times a second.  So the last list
 * seen of each program is kept, the program in front first: the one that had
 * a highlighted window last.
 */
struct Layer
{
  std::string program;
  std::vector<uint32_t> records;
};
static std::vector<Layer> layers;

/* Takes in the list of the running program and returns its name. */
static std::string read_current(void)
{
  uint8_t name[32] = { 0 };
  Layer now;
  bool front = false;

  BlueGuestRead(CurApName, name, sizeof(name) - 1);
  now.program.assign((const char *)name + 1, std::min<int>(name[0], sizeof(name) - 2));

  uint32_t record = pointer(WindowList);
  for (int i = 0; record != 0 && i < MaxWindows; i++)
    {
      if (peek(record + Visible, 1) != 0)
        {
          now.records.push_back(record);
          front = front || peek(record + Hilited, 1) != 0;
        }
      record = pointer(record + Next);
    }

  size_t at;
  for (at = 0; at < layers.size() && layers[at].program != now.program; at++)
    ;
  if (at < layers.size())
    layers.erase(layers.begin() + at);
  if (front)
    at = 0;
  if (at > layers.size())
    at = layers.size();
  layers.insert(layers.begin() + at, now);
  return now.program;
}

/* The windows of all programs, front to back.  behind, if given, marks those
   of programs that are not running just now. */
static void read_list(std::vector<GuestWindow> &out, std::vector<bool> *behind = 0)
{
  const std::string current = read_current();

  for (size_t l = 0; l < layers.size(); l++)
    for (size_t i = 0; i < layers[l].records.size(); i++)
      {
        const uint32_t record = layers[l].records[i];
        GuestWindow w;

        if (peek(record + Visible, 1) == 0 || !read_window(record, w))
          continue;
        if (l > 0)
          w.hilited = false;
        out.push_back(w);
        if (behind)
          behind->push_back(layers[l].program != current);
      }
}

/*
 * A program that quits leaves its records behind in freed memory.  Its
 * windows are erased from the screen, though: whether what is uncovered of
 * the window's top and left edges is still the black outline.
 */
static bool outlined(const Rect16 &r, const uint32_t *screen, int width, int height,
                     const std::vector<uint8_t> &covered)
{
  int seen = 0, black = 0;
  auto look = [&](int x, int y) {
    if (x < 0 || y < 0 || x >= width || y >= height || covered[(size_t)y * width + x])
      return;
    seen++;
    black += (screen[(size_t)y * width + x] & 0x00ffffff) == 0;
  };

  /* Clear of the corners, which desk accessories round off. */
  for (int x = r.left + 8; x < r.right - 8; x++)
    look(x, r.top);
  for (int y = r.top + 8; y < r.bottom - 8; y++)
    look(r.left, y);
  return black * 10 >= seen * 8;
}

static void forget(uint32_t record)
{
  for (size_t l = 0; l < layers.size(); l++)
    layers[l].records.erase(std::remove(layers[l].records.begin(), layers[l].records.end(), record),
                            layers[l].records.end());
}

/* The open menus, which the guest draws over its windows: the Menu Manager's
   record of them has an entry of 28 bytes each, a rectangle first. */
static void read_menus(std::vector<Rect16> &out)
{
  const uint32_t save = deref(MBSaveLoc);
  const unsigned last = save ? peek(save, 2) : 0;

  for (unsigned at = 28; at <= last && at <= 28 * MaxMenus; at += 28)
    {
      const Rect16 r = { (int16_t)peek(save + at, 2), (int16_t)peek(save + at + 2, 2),
                         (int16_t)peek(save + at + 4, 2), (int16_t)peek(save + at + 6, 2) };
      if (r.bottom > r.top && r.right > r.left)
        out.push_back(r);
    }
}

bool BlueWindowsPoint(uint32_t address, int *x, int *y)
{
  std::vector<GuestWindow> windows;
  size_t at;

  read_list(windows);
  for (at = 0; at < windows.size() && windows[at].address != address; at++)
    ;
  if (at == 0 || at == windows.size())
    return false;

  const GuestWindow &w = windows[at];
  /* The middle of the title bar first, clear of its boxes, then anywhere. */
  const int title = (w.bounds.top + w.contentTop) / 2;
  for (int pass = 0; pass < 2; pass++)
    for (int py = pass ? w.contentTop + 4 : title;
         py < (pass ? w.bounds.bottom - 20 : title + 1); py += 8)
      for (int px = w.bounds.left + 30; px < w.bounds.right - 30; px += 8)
        {
          bool covered = px < 0 || py < 0;

          for (size_t i = 0; i < at && !covered; i++)
            covered = px >= windows[i].bounds.left && px < windows[i].bounds.right
                      && py >= windows[i].bounds.top && py < windows[i].bounds.bottom;
          if (!covered)
            {
              *x = px;
              *y = py;
              return true;
            }
        }
  return false;
}

bool BlueWindowsAt(int x, int y)
{
  std::vector<GuestWindow> windows;

  read_list(windows);
  for (size_t i = 0; i < windows.size(); i++)
    if (x >= windows[i].bounds.left && x < windows[i].bounds.right
        && y >= windows[i].bounds.top && y < windows[i].bounds.bottom)
      return true;
  return false;
}

/* What each window looked like where it was last in the open. */
struct Kept
{
  int w, h;
  std::vector<uint32_t> pixels;         /* alpha 0: never seen there */
};
static std::map<uint32_t, Kept> kept;

void BlueWindowsRead(const uint32_t *screen, int width, int height,
                     std::vector<BlueWindowPicture> &out)
{
  std::vector<GuestWindow> windows;
  std::vector<bool> behind;
  std::vector<Rect16> menus;
  std::vector<uint8_t> covered((size_t)width * height, 0);
  std::map<uint32_t, Kept> next;
  const int bar = (int16_t)peek(MBarHeight, 2);

  read_list(windows, &behind);
  read_menus(menus);
  for (size_t i = 0; i < menus.size(); i++)
    for (int y = std::max(menus[i].top - 1, 0); y < std::min(menus[i].bottom + 2, height); y++)
      for (int x = std::max(menus[i].left - 1, 0); x < std::min(menus[i].right + 2, width); x++)
        covered[(size_t)y * width + x] = 1;

  for (size_t i = 0; i < windows.size(); i++)
    {
      const GuestWindow &g = windows[i];
      const int x0 = std::max(g.bounds.left, 0), y0 = std::max(g.bounds.top, 0);
      const int x1 = std::min(g.bounds.right, width), y1 = std::min(g.bounds.bottom, height);
      const int w = x1 - x0, h = y1 - y0;

      /* A window over the whole screen is a desktop, not to be shown. */
      if (w <= 0 || h <= 0 || next.count(g.address)
          || (w >= width && h >= height - std::max(bar, 0)))
        continue;
      if (behind[i] && !outlined(g.bounds, screen, width, height, covered))
        {
          forget(g.address);
          continue;
        }

      Kept k;
      k.w = g.bounds.right - g.bounds.left;
      k.h = g.bounds.bottom - g.bounds.top;
      const int left = g.bounds.left, top = g.bounds.top;
      std::map<uint32_t, Kept>::iterator was = kept.find(g.address);
      if (was != kept.end() && was->second.w == k.w && was->second.h == k.h)
        k.pixels.swap(was->second.pixels);      /* moved or not */
      else
        k.pixels.assign((size_t)k.w * k.h, 0);

      out.push_back(BlueWindowPicture());
      BlueWindowPicture &p = out.back();
      p.w = w;
      p.h = h;
      p.pixels.assign((size_t)w * h, 0);
      walk_region(g.region, [&](int y, int from, int to) {
        if (y < y0 || y >= y1)
          return;
        for (int x = std::max(from, x0); x < std::min(to, x1); x++)
          {
            const size_t at = (size_t)y * width + x;
            uint32_t &seen = k.pixels[(size_t)(y - top) * k.w + (x - left)];

            if (!covered[at])
              {
                covered[at] = 1;
                seen = screen[at];
              }
            p.pixels[(size_t)(y - y0) * w + (x - x0)] = seen ? seen : 0xffdddddd;
          }
      });
      Kept &n = next[g.address];
      n.pixels.swap(k.pixels);
      n.w = k.w;
      n.h = k.h;

      BlueEmuWindow &info = p.info;
      memset(&info, 0, sizeof(info));
      info.address = g.address;
      info.layer = 0;
      info.x = x0;
      info.y = y0;
      info.w = w;
      info.h = h;
      info.contentTop = g.contentTop;
      info.hilited = g.hilited;
      snprintf(info.title, sizeof(info.title), "%s", g.title.c_str());
    }
  kept.swap(next);
}
