/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

/*
 * The guest's windows and programs, for Blue.  Everything here runs on the
 * guest's thread, as a program asks for events.
 */

#include "shared.h"

#include <base/common.h>
#include <quickdraw/region.h>
#include <wind/wind.h>
#include <menu/menu.h>
#include <vdriver/vdriver.h>
#include <rsys/process.h>
#include <util/macstrings.h>
#include <AliasMgr.h>
#include <AppleEvents.h>
#include <Finder.h>
#include <osevent/osevent.h>
#include <FileMgr.h>
#include <ProcessMgr.h>
#include <SegmentLdr.h>
#include <syn68k_public.h>

#include <algorithm>
#include <cstring>

using namespace Executor;

namespace
{

/* The rectangles a region is made of. */
std::vector<Box> boxes(RgnHandle region)
{
  std::vector<Box> out;

  if (!region || !*region)
    {
      return out;
    }

  RgnPtr r = *region;
  int size = r->rgnSize & 0x7FFF;

  if (size <= 10)
    {
      Box b = { r->rgnBBox.left, r->rgnBBox.top, r->rgnBBox.right,
                r->rgnBBox.bottom };

      if (b.right > b.left && b.bottom > b.top)
        {
          out.push_back(b);
        }
      return out;
    }

  const GUEST<INTEGER> *data = reinterpret_cast<const GUEST<INTEGER> *>(r) + 5;
  std::vector<int16_t> words(data, data + (size - 10) / 2);

  if (words.empty() || words.back() != RGN_STOP)
    {
      return out;
    }
  forEachRect(words.begin(), [&](int l, int t, int right, int b) {
    out.push_back({ l, t, right, b });
  });
  return out;
}

Box bounds(const std::vector<Box> &list)
{
  Box all = { 32767, 32767, -32768, -32768 };

  for (const Box &b : list)
    {
      all.left = std::min(all.left, b.left);
      all.top = std::min(all.top, b.top);
      all.right = std::max(all.right, b.right);
      all.bottom = std::max(all.bottom, b.bottom);
    }
  return all;
}

/*
 * The open menus.  Those of the menu bar, which Blue works for its own menus,
 * are only to be kept out of the windows' pictures; a pop-up menu, which the
 * user works, is shown as a window of its own.
 */
void openMenus(std::vector<Box> &hidden, std::vector<Seen> &popups)
{
  Handle save = LM(MBSaveLoc);
  Handle list = LM(MenuList);

  if (!save || !*save || !list || !*list)
    {
      return;
    }

  Ptr saved = *save, menus = *list;
  int last = reinterpret_cast<mbdfheader *>(saved)->lastMBSave;
  int barEnd = *reinterpret_cast<GUEST<INTEGER> *>(menus);
  bool bar = false;

  for (int at = sizeof(mbdfentry), n = 0; at <= last && n < 8;
       at += sizeof(mbdfentry), n++)
    {
      auto entry = reinterpret_cast<mbdfentry *>(reinterpret_cast<char *>(saved) + at);
      Box b = { entry->mbRectSave.left - 1, entry->mbRectSave.top - 1,
                entry->mbRectSave.right + 2, entry->mbRectSave.bottom + 2 };

      if (n == 0)
        {
          bar = entry->mbMLOffset <= barEnd && b.top <= LM(MBarHeight) + 1;
        }
      if (bar)
        {
          hidden.push_back(b);
        }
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

mac_string macString(const std::string &utf8or)
{
  return mac_string(utf8or.begin(), utf8or.end());
}

/* The process with this number, as the Process Manager knows it. */
ProcessSerialNumber serialNumber(uint32_t pid)
{
  ProcessSerialNumber psn;

  psn.highLongOfPSN = 0;
  psn.lowLongOfPSN = pid;
  return psn;
}

uint32_t frontProcess(void)
{
  for (const ROMlib_host_process &p : ROMlib_host_processes())
    {
      if (p.front)
        {
          return p.pid;
        }
    }
  return 0;
}

OSErr launch(FSSpec &app)
{
  LaunchParamBlockRec pb = {};

  pb.launchBlockID = extendedBlock;
  pb.launchEPBLength = extendedBlockLen;
  pb.launchControlFlags = launchContinue | launchNoFileFlags;
  pb.launchAppSpec = &app;
  return LaunchApplication(&pb);
}

/* The application of this creator on any volume. */
bool applicationFor(OSType creator, FSSpec &app)
{
  for (int i = 1; i < 32; i++)
    {
      HParamBlockRec volume = {};
      Str255 name;

      volume.volumeParam.ioNamePtr = name;
      volume.volumeParam.ioVolIndex = i;
      if (PBHGetVInfo(&volume, false) != noErr)
        {
          break;
        }
      DTPBRec dt = {};

      dt.ioVRefNum = volume.volumeParam.ioVRefNum;
      if (PBDTGetPath(&dt) != noErr)
        {
          continue;
        }
      Str255 found;

      dt.ioNamePtr = found;
      dt.ioFileCreator = creator;
      dt.ioIndex = 0;
      if (PBDTGetAPPL(&dt, false) == noErr
          && FSMakeFSSpec(volume.volumeParam.ioVRefNum, dt.ioAPPLParID, found,
                          &app) == noErr)
        {
          return true;
        }
    }
  return false;
}

/* Asks a running program to open the file. */
void sendOpen(ProcessSerialNumber &to, FSSpec &file)
{
  GUEST<AEDesc> target;
  GUEST<AppleEvent> event, reply;
  GUEST<AEDescList> list;
  GUEST<AliasHandle> alias;
  GUEST<ProcessSerialNumber> psn[1];

  psn[0] = *reinterpret_cast<GUEST<ProcessSerialNumber> *>(&to);
  if (C_NewAlias(nullptr, &file, &alias) != noErr
      || C_AECreateDesc("psn "_4, &to, sizeof(to), reinterpret_cast<AEDesc *>(&target)) != noErr)
    {
      return;
    }
  if (C_AECreateAppleEvent("aevt"_4, "odoc"_4, &target, -1, 0, &event) == noErr
      && C_AECreateList(nullptr, 0, false, &list) == noErr)
    {
      AEDesc item;
      AliasHandle handle = alias;

      if (C_AECreateDesc("alis"_4, *handle, GetHandleSize((Handle)handle), &item) == noErr)
        {
          C_AEPutDesc(&list, 0, &item);
          C_AEPutParamDesc(&event, "----"_4, reinterpret_cast<AEDesc *>(&list));
          C_AESend(&event, &reply, kAENoReply, kAENormalPriority, 60,
                   nullptr, nullptr);
          C_AEDisposeDesc(&item);
        }
    }
}

/* The same request as sendOpen's, as the bytes the Finder of a classic disk
   reads; it cannot read an event made by Executor's Apple Event Manager. */
void openInFinder(ProcessSerialNumber &finder, FSSpec &file)
{
  GUEST<AliasHandle> alias;

  if (C_NewAlias(nullptr, &file, &alias) != noErr)
    {
      return;
    }

  AliasHandle handle = alias;
  const int32_t size = GetHandleSize((Handle)handle);
  struct
  {
    GUEST<OSType> signature;
    GUEST<int16_t> major, minor;
    GUEST<OSType> interactKey, interactType;
    GUEST<int32_t> interactSize;
    GUEST<OSType> interact, end, key, type;
    GUEST<int32_t> size;
  } head = { "aevt"_4, 1, 1, "inte"_4, "enum"_4, 4, "alwi"_4, ";;;;"_4,
             "----"_4, "alis"_4, size };
  std::vector<uint8_t> message(sizeof(head) + size + (size & 1));

  memcpy(message.data(), &head, sizeof(head));
  memcpy(message.data() + sizeof(head), *handle, size);
  ROMlib_hle_post_from_system(&finder, "aevt"_4, "odoc"_4, 0,
                              (Ptr)message.data(), message.size());
  DisposeHandle((Handle)handle);
}

}

Layout BlueReadLayout(void)
{
  Layout out;

  if (!vdriver)
    {
      return out;
    }
  out.width = vdriver->width();
  out.height = vdriver->height();

  openMenus(out.hidden, out.windows);
  for (const ROMlib_host_window &host : ROMlib_host_windows())
    {
      WindowPeek window = host.window;

      if (out.windows.size() >= 64 || !WINDOW_VISIBLE(window))
        {
          continue;
        }

      Seen s = {};

      s.shape = boxes(WINDOW_STRUCT_REGION(window));
      std::vector<Box> content = boxes(WINDOW_CONT_REGION(window));

      if (s.shape.empty() || content.empty())
        {
          continue;
        }

      Box all = bounds(s.shape);
      int bar = LM(MBarHeight);

      /* A window over the whole screen, as games have, stays under the menu
         bar: one as large as the host's screen would be drawn over all
         other windows, its own program's dialogs among them. */
      if (all.left <= 0 && all.right >= out.width && all.bottom >= out.height)
        {
          all = { 0, std::max(all.top, std::max(bar, 1)), out.width, out.height };
        }
      for (Box &b : s.shape)
        {
          b = { std::max(b.left, all.left), std::max(b.top, all.top),
                std::min(b.right, all.right), std::min(b.bottom, all.bottom) };
        }
      s.shape.erase(std::remove_if(s.shape.begin(), s.shape.end(), [](const Box &b) {
                      return b.right <= b.left || b.bottom <= b.top;
                    }), s.shape.end());
      if (s.shape.empty())
        {
          continue;
        }

      s.info.address = US_TO_SYN68K(window);
      s.info.layer = host.pid;
      s.info.x = all.left;
      s.info.y = all.top;
      s.info.w = all.right - all.left;
      s.info.h = all.bottom - all.top;
      s.info.contentTop = std::max(bounds(content).top, all.top);
      s.info.hilited = WINDOW_HILITED(window) != 0;
      s.info.floating = host.pid == 0;

      StringHandle title = WINDOW_TITLE(window);

      if (title && *title)
        {
          unsigned length = (*title)[0];

          memcpy(s.info.title, *title + 1, length);
          s.info.title[length] = 0;
        }
      out.windows.push_back(std::move(s));
    }
  return out;
}

std::vector<BlueEmuApp> BlueReadApps(void)
{
  std::vector<BlueEmuApp> out;

  for (const ROMlib_host_process &p : ROMlib_host_processes())
    {
      if (out.size() >= BlueEmuAppMax)
        {
          break;
        }

      BlueEmuApp app = {};

      app.id = p.pid;
      memcpy(app.name, p.name.data(), std::min<size_t>(p.name.size(), 31));
      app.finder = p.finder;
      app.partition = p.partition;
      app.partitionSize = p.partitionSize;
      out.push_back(app);
    }
  return out;
}

void BlueFront(uint32_t pid)
{
  ProcessSerialNumber psn = serialNumber(pid);

  C_SetFrontProcess(&psn);
}

void BlueSelect(uint32_t wanted)
{
  for (const ROMlib_host_window &host : ROMlib_host_windows())
    {
      if (US_TO_SYN68K(host.window) != wanted)
        {
          continue;
        }
      if (host.pid != 0 && host.pid != frontProcess())
        {
          BlueFront(host.pid);
        }
      else
        {
          SelectWindow(reinterpret_cast<WindowPtr>(host.window));
        }
      return;
    }
}

void BlueQuitProgram(uint32_t pid)
{
  ProcessSerialNumber psn = serialNumber(pid);

  if (!ROMlib_process_puppet_quit(&psn))
    {
      /* A Quit as the Process Manager's own Shut Down sends it: the bytes
         both Executor's and Apple's Apple Event Manager read.  No
         parameters; it may interact with the user. */
      struct
      {
        GUEST<OSType> signature;
        GUEST<int16_t> major, minor;
        GUEST<OSType> interactKey, interactType;
        GUEST<int32_t> interactSize;
        GUEST<OSType> interact, end;
      } message = { "aevt"_4, 1, 1, "inte"_4, "enum"_4, 4, "alwi"_4, ";;;;"_4 };

      ROMlib_hle_post_from_system(&psn, "aevt"_4, "quit"_4, 0,
                                  (Ptr)&message, sizeof(message));
    }
}

/* "macPath" is "Volume:Folder:Name" in MacRoman: a program is started, a
   document given to the program "pid", or else to the one that made it. */
void BlueOpenFile(const std::string &macPath, uint32_t pid)
{
  mac_string path = macString(macPath);
  Str255 name;

  if (path.size() > 255)
    {
      return;
    }
  name[0] = path.size();
  memcpy(name + 1, path.data(), path.size());

  FSSpec file, app;
  FInfo info;

  const bool made = FSMakeFSSpec(0, 0, name, &file) == noErr;

  /* A disk or folder ("Name:") is for the Finder to open a window on.
     Executor's own system has no Finder, but its Browser shows the disks. */
  if (made && !macPath.empty() && macPath.back() == ':')
    {
      ProcessSerialNumber finder = serialNumber(0);

      if (ROMlib_process_with_signature("MACS"_4, &finder))
        {
          openInFinder(finder, file);
        }
      return;
    }
  if (!made || FSpGetFInfo(&file, &info) != noErr)
    {
      fprintf(stderr, "cannot open %s\n", macPath.c_str());
      return;
    }
  if (info.fdType == "APPL"_4)
    {
      launch(file);
      return;
    }

  ProcessSerialNumber psn = serialNumber(pid);

  if (pid == 0
      && !ROMlib_process_with_signature(info.fdCreator, &psn))
    {
      if (!applicationFor(info.fdCreator, app) || launch(app) != noErr
          || !ROMlib_process_with_signature(info.fdCreator, &psn))
        {
          fprintf(stderr, "no program to open %s\n", macPath.c_str());
          return;
        }
    }
  sendOpen(psn, file);
}
