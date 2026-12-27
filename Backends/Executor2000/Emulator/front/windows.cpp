/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * The guest's windows and running program, for Blue.  Everything here runs on
 * the emulator thread: publishWindows() at an interrupt safe point, where it
 * only reads, and readProgram() as the program asks for events.
 */

#include "blue.h"
#include "blue_shm.h"

#include <quickdraw/region.h>
#include <wind/wind.h>
#include <menu/menu.h>
#include <ResourceMgr.h>
#include <SegmentLdr.h>

#include <algorithm>
#include <cstring>

using namespace Executor;

namespace
{

struct Box
{
    int left, top, right, bottom;
};

/* The rectangles a region is made of. */
std::vector<Box> boxes(RgnHandle region)
{
    std::vector<Box> out;

    if(!region || !*region)
        return out;

    RgnPtr r = *region;
    int size = r->rgnSize & 0x7FFF;

    if(size <= 10)
    {
        Box b = { r->rgnBBox.left, r->rgnBBox.top, r->rgnBBox.right,
                  r->rgnBBox.bottom };

        if(b.right > b.left && b.bottom > b.top)
            out.push_back(b);
        return out;
    }

    const GUEST<INTEGER> *data = reinterpret_cast<const GUEST<INTEGER> *>(r) + 5;
    std::vector<int16_t> words(data, data + (size - 10) / 2);

    if(words.empty() || words.back() != RGN_STOP)
        return out;
    forEachRect(words.begin(), [&](int l, int t, int right, int b) {
        out.push_back({ l, t, right, b });
    });
    return out;
}

Box bounds(const std::vector<Box> &list)
{
    Box all = { 32767, 32767, -32768, -32768 };

    for(const Box &b : list)
    {
        all.left = std::min(all.left, b.left);
        all.top = std::min(all.top, b.top);
        all.right = std::max(all.right, b.right);
        all.bottom = std::max(all.bottom, b.bottom);
    }
    return all;
}

struct Seen
{
    BlueSharedWindow info;
    std::vector<Box> shape; /* on the screen */
};

/*
 * The open menus.  Those of the menu bar, which Blue works for its own menus,
 * are only to be kept out of the windows' pictures; a pop-up menu, which the
 * user works, is shown as a window of its own.
 */
void openMenus(std::vector<Box> &hidden, std::vector<Seen> &popups)
{
    Handle save = LM(MBSaveLoc);
    Handle list = LM(MenuList);

    if(!save || !*save || !list || !*list)
        return;

    Ptr saved = *save, menus = *list;
    int last = reinterpret_cast<mbdfheader *>(saved)->lastMBSave;
    int barEnd = *reinterpret_cast<GUEST<INTEGER> *>(menus);
    bool bar = false;

    for(int at = sizeof(mbdfentry), n = 0; at <= last && n < 8;
        at += sizeof(mbdfentry), n++)
    {
        auto entry = reinterpret_cast<mbdfentry *>(reinterpret_cast<char *>(saved) + at);
        Box b = { entry->mbRectSave.left - 1, entry->mbRectSave.top - 1,
                  entry->mbRectSave.right + 2, entry->mbRectSave.bottom + 2 };

        if(n == 0)
            bar = entry->mbMLOffset <= barEnd && b.top <= LM(MBarHeight) + 1;
        if(bar)
            hidden.push_back(b);
        else
        {
            Seen popup = {};

            popup.info.address = US_TO_SYN68K(entry);
            popup.info.x = b.left;
            popup.info.y = popup.info.contentTop = b.top;
            popup.info.w = b.right - b.left;
            popup.info.h = b.bottom - b.top;
            popup.info.hilited = popup.info.floating = 1;
            popup.shape = { b };
            popups.insert(popups.begin(), popup);
        }
    }
}

}

void BlueVideoDriver::publishWindows()
{
    publish();

    std::vector<Box> hidden;
    std::vector<Seen> seen;

    openMenus(hidden, seen);

    WindowPeek window = LM(WindowList);

    for(int n = 0; window && n < 200 && seen.size() < BlueWindowMax;
        n++, window = WINDOW_NEXT_WINDOW(window))
    {
        if(!WINDOW_VISIBLE(window))
            continue;

        Seen s = {};
        s.shape = boxes(WINDOW_STRUCT_REGION(window));
        std::vector<Box> content = boxes(WINDOW_CONT_REGION(window));

        if(s.shape.empty() || content.empty())
            continue;

        Box all = bounds(s.shape);
        int bar = LM(MBarHeight);

        /* A window over the whole screen, as games have, stays under the menu
           bar: one as large as the host's screen would be drawn over all
           other windows, its own program's dialogs among them. */
        if(all.left <= 0 && all.right >= width() && all.bottom >= height())
            all = { 0, std::max(all.top, std::max(bar, 1)), width(), height() };
        for(Box &b : s.shape)
            b = { std::max(b.left, all.left), std::max(b.top, all.top),
                  std::min(b.right, all.right), std::min(b.bottom, all.bottom) };
        s.shape.erase(std::remove_if(s.shape.begin(), s.shape.end(), [](const Box &b) {
                          return b.right <= b.left || b.bottom <= b.top;
                      }), s.shape.end());
        if(s.shape.empty())
            continue;

        s.info.address = US_TO_SYN68K(window);
        s.info.x = all.left;
        s.info.y = all.top;
        s.info.w = all.right - all.left;
        s.info.h = all.bottom - all.top;
        s.info.contentTop = std::max(bounds(content).top, all.top);
        s.info.hilited = WINDOW_HILITED(window) != 0;

        StringHandle title = WINDOW_TITLE(window);

        if(title && *title)
        {
            unsigned length = (*title)[0];

            std::memcpy(s.info.title, *title + 1, length);
            s.info.title[length] = 0;
        }
        seen.push_back(std::move(s));
    }

    BlueSharedWindows *out = BlueWindowList(shared_);
    size_t room = BluePoolPixels(shared_->maxWidth, shared_->maxHeight);
    size_t used = 0;
    bool changed = false;
    std::map<uint32_t, Picture> pictures;

    std::lock_guard lk(mutex_);

    if(buffer_.empty())
        return;

    int screenWidth = width(), screenHeight = height();

    /* Which window shows at each pixel of the screen. */
    owner_.assign((size_t)screenWidth * screenHeight, 0xFF);

    auto paint = [&](const Box &b, uint8_t who) {
        int left = std::max(b.left, 0), right = std::min(b.right, screenWidth);

        for(int y = std::max(b.top, 0); y < std::min(b.bottom, screenHeight) && left < right; y++)
            std::memset(&owner_[(size_t)y * screenWidth + left], who, right - left);
    };
    for(size_t i = seen.size(); i-- > 0;)
        for(const Box &b : seen[i].shape)
            paint(b, i);
    for(const Box &b : hidden)
        paint(b, 0xFF);

    out->sequence.fetch_add(1);
    out->count = 0;
    for(size_t i = 0; i < seen.size(); i++)
    {
        BlueSharedWindow &info = seen[i].info;

        if(info.w <= 0 || info.h <= 0 || (size_t)info.w * info.h > room - used)
            continue;

        Picture picture = std::move(pictures_[info.address]);
        bool redrawn = picture.w != info.w || picture.h != info.h;

        if(redrawn)
        {
            /* Resized: what was there stays, from the top left. */
            std::vector<uint32_t> fresh((size_t)info.w * info.h, 0);

            for(const Box &b : seen[i].shape)
                for(int y = b.top - info.y; y < b.bottom - info.y; y++)
                    std::fill_n(&fresh[(size_t)y * info.w + b.left - info.x],
                                b.right - b.left, 0xFFFFFFFF);
            for(int y = 0; y < std::min(picture.h, info.h); y++)
                for(int x = 0; x < std::min(picture.w, info.w); x++)
                    if(fresh[(size_t)y * info.w + x] && picture.pixels[(size_t)y * picture.w + x])
                        fresh[(size_t)y * info.w + x] = picture.pixels[(size_t)y * picture.w + x];
            picture.pixels = std::move(fresh);
            picture.w = info.w;
            picture.h = info.h;
        }
        for(const Box &b : seen[i].shape)
        {
            int left = std::max(b.left, 0), right = std::min(b.right, screenWidth);

            for(int y = std::max(b.top, 0); y < std::min(b.bottom, screenHeight); y++)
                for(int x = left; x < right; x++)
                {
                    size_t at = (size_t)y * screenWidth + x;
                    uint32_t &to = picture.pixels[(size_t)(y - info.y) * info.w + x - info.x];

                    if(owner_[at] == i && to != (buffer_[at] | 0xFF000000))
                    {
                        to = buffer_[at] | 0xFF000000;
                        redrawn = true;
                    }
                }
        }
        if(redrawn)
        {
            /* Never one used before: a new window can get an old one's
               address, and Blue must not take it for unchanged. */
            picture.version = ++versions_;
            changed = true;
        }
        info.version = picture.version;
        info.offset = used;
        std::memcpy(BluePool(shared_) + used, picture.pixels.data(),
                    picture.pixels.size() * 4);
        used += picture.pixels.size();

        changed = changed || std::memcmp(&out->window[out->count], &info, sizeof(info)) != 0;
        out->window[out->count++] = info;
        pictures[info.address] = std::move(picture);
    }
    changed = changed || pictures.size() != pictures_.size();
    pictures_ = std::move(pictures);

    for(int i = 0; i < BlueRangeMax; i++)
    {
        out->offset[i] = ROMlib_offsets[i];
        out->size[i] = ROMlib_sizes[i];
    }
    out->sequence.fetch_add(1, std::memory_order_release);
    if(changed)
        shared_->serial.fetch_add(1);
}

/* The icon the program's bundle gives to applications, in black and white:
   32 pixels square, with its mask. */
static bool programIcon(uint32_t *out)
{
    INTEGER id = 128;
    Handle bundle = nullptr;

    if(Count1Resources("BNDL"_4) > 0)
        bundle = Get1IndResource("BNDL"_4, 1);
    if(bundle && *bundle)
    {
        Ptr data = *bundle;
        const uint8_t *p = reinterpret_cast<const uint8_t *>(data);
        const uint8_t *end = p + GetHandleSize(bundle);
        auto word = [](const uint8_t *at) { return at[0] << 8 | at[1]; };
        int local = -1;

        for(int i = 1; i <= Count1Resources("FREF"_4) && local < 0; i++)
        {
            Handle ref = Get1IndResource("FREF"_4, i);

            if(!ref || !*ref || GetHandleSize(ref) < 6)
                continue;

            Ptr refData = *ref;

            if(std::memcmp(refData, "APPL", 4) == 0)
                local = word(reinterpret_cast<const uint8_t *>(refData) + 4);
        }
        /* Per type: its name, a count less one, and local and real ids. */
        for(const uint8_t *type = p + 8; local >= 0 && type + 6 <= end;)
        {
            int count = word(type + 4) + 1;
            const uint8_t *pair = type + 6;

            if(pair + 4 * count > end)
                break;
            if(std::memcmp(type, "ICN#", 4) == 0)
                for(int i = 0; i < count; i++)
                    if(word(pair + 4 * i) == local)
                        id = word(pair + 4 * i + 2);
            type = pair + 4 * count;
        }
    }

    Handle icon = Get1Resource("ICN#"_4, id);

    if(!icon || !*icon || GetHandleSize(icon) < 256)
        return false;

    Ptr iconData = *icon;
    const uint8_t *bits = reinterpret_cast<const uint8_t *>(iconData);

    for(int i = 0; i < BlueIconSide * BlueIconSide; i++)
    {
        int bit = 7 - (i & 7);

        out[i] = !(bits[128 + i / 8] >> bit & 1) ? 0
            : (bits[i / 8] >> bit & 1) ? 0xFF000000
                                       : 0xFFFFFFFF;
    }
    return true;
}

void BlueVideoDriver::readProgram()
{
    const uint8_t *p = reinterpret_cast<const uint8_t *>(LM(CurApName));
    std::string name(reinterpret_cast<const char *>(p + 1), std::min<int>(p[0], 31));
    INTEGER file = LM(CurApRefNum);

    if(name == program_ && file == programFile_)
        return;
    program_ = name;
    programFile_ = file;

    BlueSharedWindows *out = BlueWindowList(shared_);
    INTEGER before = CurResFile();
    uint32_t icon[BlueIconSide * BlueIconSide];

    UseResFile(file);
    bool drawn = ResError() == noErr && programIcon(icon);
    UseResFile(before);

    out->sequence.fetch_add(1);
    out->id = name.empty() ? 0 : ++launches_;
    std::memset(out->name, 0, sizeof(out->name));
    std::memcpy(out->name, name.data(), name.size());
    out->finder = name == "Browser";
    out->partition = US_TO_SYN68K(LM(ApplZone));
    out->partitionSize = US_TO_SYN68K(LM(ApplLimit)) - out->partition;
    out->iconSize = drawn ? BlueIconSide : 0;
    if(drawn)
        std::memcpy(out->icon, icon, sizeof(icon));
    out->sequence.fetch_add(1, std::memory_order_release);
}

/* Called as the program asks for events: here the system may be called. */
void BlueVideoDriver::noteUpdatesDone()
{
    static bool busy;

    if(busy)
        return;
    busy = true;
    readProgram();
    if(uint32_t wanted = select_.exchange(0))
    {
        WindowPeek window = LM(WindowList);

        for(int n = 0; window && n < 200; n++, window = WINDOW_NEXT_WINDOW(window))
            if(US_TO_SYN68K(window) == wanted)
            {
                SelectWindow(reinterpret_cast<WindowPtr>(window));
                break;
            }
    }
    busy = false;
}
