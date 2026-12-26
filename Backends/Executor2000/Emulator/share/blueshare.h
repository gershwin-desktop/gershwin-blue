/*
 * Executor 2000's part of Blue's file sharing.
 *
 * Copyright (c) 2026 Simon Peter
 * SPDX-License-Identifier: GPL-2.0-or-later
 *
 * The volume with the user's files is kept as the other backends keep it:
 * resource forks in .rsrc/<name>, Finder information in the attribute
 * user.com.apple.FinderInfo or else .finf/<name>, names converted by
 * BlueMacName.h, and only what BlueReach.h allows.
 */
#pragma once

#include "item.h"

#include <string>

namespace Executor
{
/* Whether "root" is the folder Blue shares. */
bool BlueIsSharedRoot(const fs::path& root);

/* The one format of the shared volume. */
class BlueItemFactory : public ItemFactory
{
    std::string shared_;

public:
    explicit BlueItemFactory(const fs::path& shared) : shared_(shared.string()) {}

    bool isHidden(const fs::directory_entry& e) override;
    FileRepPtr createRepForFile(ItemCache& itemcache, FileItem& item,
        const fs::directory_entry& e, ProbeTrace& trace) override;
    void createFile(const fs::path& newPath) override;
};

/* Folders: whether this one may be removed or moved, and what goes with it. */
bool BlueMayRemove(const fs::path& path);
void BlueMoveCompanions(const fs::path& from, const fs::path& to);
void BlueRemoveCompanions(const fs::path& path);

/* Names, both without Executor's own '/' and ':' exchange. */
std::string BlueGuestName(const char *host);
std::string BlueNewHostName(const std::string& macRoman);

/* Where the Mac's desktop, Trash or temporary items are when all of "/" is
   shared, made if need be; empty otherwise. */
std::string BlueVolumeFolder(uint32_t folderType);
}
