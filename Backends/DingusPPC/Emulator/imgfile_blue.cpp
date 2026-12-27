/*
 * Copyright (c) 2026 Simon Peter
 * Driver interface parts follow DingusPPC,
 * (C) 2018-26 The DingusPPC Development Team.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* DingusPPC's disk and ROM image files.  A Mac reads a hard disk through a
   partition map and a disk driver.  A disk that is a bare HFS volume gets
   both from a header file in front of it, as Infinite Mac does; what the guest
   writes into the header is not kept.  The shared folder's volume, when there
   is one, follows as a second partition of the same disk.

   A file named "something.blueslot" is one of Blue's removable drives: the
   description of a disk (BlueDisk.h), read in its place.  It is put into a
   CD-ROM drive (drives_blue.cpp), so it is never written, and closing it while
   the machine runs means the guest ejected it, which removes the file. */

#include <cpu/ppc/ppcemu.h>
#include <utils/imgfile.h>

#include <algorithm>
#include <cstring>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

#include "BlueDisk.h"
#include "blue.h"

/* The entry of the HFS partition in the header's map, counted in blocks. */
static const size_t HfsEntry = 9 * 512;

class ImgFile::Impl {
public:
    int fd = -1;
    uint64_t size = 0;                  /* of the file */
    int shared = -1;                    /* the second volume, behind it */
    uint64_t sharedSize = 0;
    std::vector<uint8_t> header;        /* in front of it */
    BlueDisk *slot = nullptr;           /* or a disk in one of Blue's drives */
    std::string slotPath;
    struct stat slotStat;               /* to tell it from a later one */
};

ImgFile::ImgFile() : impl(std::make_unique<Impl>()) {}
ImgFile::~ImgFile() { this->close(); }

static void put32(std::vector<uint8_t> &to, size_t at, uint32_t value)
{
    for (int i = 0; i < 4; i++)
        to[at + i] = value >> (24 - 8 * i);
}

/* Reads or writes what of "length" at "offset" is in the part of the disk that
   "fd" holds, from "from" up to "from + size". */
template <typename Byte, typename Transfer>
static uint64_t part(Transfer transfer, int fd, uint64_t from, uint64_t size,
                     Byte *buf, uint64_t offset, uint64_t length)
{
    if (offset < from || offset >= from + size)
        return 0;
    ssize_t n = transfer(fd, buf, std::min(length, from + size - offset),
                         offset - from);
    return n > 0 ? n : 0;
}

/* Adds the volume in "path" to the header's partition map, after the HFS
   partition, which is the last one in use. */
static int add_shared(std::vector<uint8_t> &header, uint64_t before,
                      const std::string &path, uint64_t &size)
{
    struct stat st;
    uint8_t mdb[2];
    int fd = ::open(path.c_str(), O_RDWR);

    if (fd < 0)
        return -1;
    if (fstat(fd, &st) != 0 || pread(fd, mdb, 2, 1024) != 2 || mdb[0] != 'B'
        || mdb[1] != 'D') {
        ::close(fd);
        return -1;
    }
    size = st.st_size / 512 * 512;

    uint8_t *entry = header.data() + HfsEntry + 512;
    memcpy(entry, header.data() + HfsEntry, 512);
    memset(entry + 16, 0, 32);
    memcpy(entry + 16, "Shared", 6);
    for (size_t at = 512; at <= HfsEntry + 512; at += 512)
        put32(header, at + 4, HfsEntry / 512 + 1);      /* entries in the map */
    put32(header, HfsEntry + 512 + 8, before / 512);    /* where it starts */
    put32(header, HfsEntry + 512 + 12, size / 512);
    put32(header, HfsEntry + 512 + 84, size / 512);
    return fd;
}

bool ImgFile::open(const std::string &path)
{
    struct stat st;
    uint8_t mdb[2];

    this->close();
    if (BlueIsSlot(path)) {
        if (stat(path.c_str(), &impl->slotStat) != 0)
            return false;
        impl->slot = BlueDiskOpen(path.c_str());
        impl->slotPath = path;
        return impl->slot != nullptr;
    }
    impl->fd = ::open(path.c_str(), O_RDWR);
    if (impl->fd < 0)
        impl->fd = ::open(path.c_str(), O_RDONLY);
    if (impl->fd < 0 || fstat(impl->fd, &st) != 0) {
        this->close();
        return false;
    }
    impl->size = st.st_size;

    /* "BD" where an HFS volume keeps its master directory block. */
    if (pread(impl->fd, mdb, 2, 1024) == 2 && mdb[0] == 'B' && mdb[1] == 'D'
        && !blueDiskHeader.empty()) {
        int header = ::open(blueDiskHeader.c_str(), O_RDONLY);
        if (header >= 0 && fstat(header, &st) == 0 && (size_t)st.st_size > HfsEntry + 512) {
            impl->header.resize(st.st_size);
            if (pread(header, impl->header.data(), st.st_size, 0) != st.st_size)
                impl->header.clear();
        }
        if (header >= 0)
            ::close(header);
        if (impl->header.empty()) {
            this->close();
            return false;
        }
        put32(impl->header, 4, (impl->header.size() + impl->size) / 512);
        put32(impl->header, HfsEntry + 12, impl->size / 512);
        put32(impl->header, HfsEntry + 84, impl->size / 512);
        if (!blueDiskShared.empty() && impl->size % 512 == 0) {
            impl->shared = add_shared(impl->header, impl->header.size() + impl->size,
                                      blueDiskShared, impl->sharedSize);
            put32(impl->header, 4, this->size() / 512);
        }
    }
    return true;
}

void ImgFile::close()
{
    if (impl->slot != nullptr) {
        struct stat st;

        BlueDiskClose(impl->slot);
        impl->slot = nullptr;
        /* Not a new disk that Blue has put there meanwhile. */
        if (power_on && stat(impl->slotPath.c_str(), &st) == 0
            && st.st_ino == impl->slotStat.st_ino && st.st_dev == impl->slotStat.st_dev)
            unlink(impl->slotPath.c_str());
    }
    if (impl->fd >= 0)
        ::close(impl->fd);
    impl->fd = -1;
    impl->size = 0;
    if (impl->shared >= 0)
        ::close(impl->shared);
    impl->shared = -1;
    impl->sharedSize = 0;
    impl->header.clear();
}

uint64_t ImgFile::size() const
{
    /* Whole CD sectors, so that the end of a disk of 512 byte blocks is not
       cut off. */
    if (impl->slot != nullptr)
        return (BlueDiskSize(impl->slot) + 2047) / 2048 * 2048;
    return impl->header.size() + impl->size + impl->sharedSize;
}

uint64_t ImgFile::read(void *buf, uint64_t offset, uint64_t length) const
{
    uint8_t *to = static_cast<uint8_t *>(buf);
    uint64_t done = 0;
    const uint64_t front = impl->header.size();

    if (impl->slot != nullptr) {
        /* What is past the end, or cannot be fetched, reads as zeros. */
        const uint64_t disk = BlueDiskSize(impl->slot);

        if (offset < disk)
            done = BlueDiskRead(impl->slot, to, offset, std::min(length, disk - offset));
        memset(to + done, 0, length - done);
        return length;
    }
    if (offset < front) {
        done = std::min(length, front - offset);
        memcpy(to, impl->header.data() + offset, done);
    }
    done += part(pread, impl->fd, front, impl->size, to + done, offset + done,
                 length - done);
    done += part(pread, impl->shared, front + impl->size, impl->sharedSize,
                 to + done, offset + done, length - done);
    return done;
}

uint64_t ImgFile::write(const void *buf, uint64_t offset, uint64_t length)
{
    const uint8_t *from = static_cast<const uint8_t *>(buf);
    uint64_t done = 0;
    const uint64_t front = impl->header.size();

    if (impl->slot != nullptr)
        return 0;
    if (offset < front) {
        done = std::min(length, front - offset);
        memcpy(impl->header.data() + offset, from, done);
    }
    done += part(pwrite, impl->fd, front, impl->size, from + done, offset + done,
                 length - done);
    done += part(pwrite, impl->shared, front + impl->size, impl->sharedSize,
                 from + done, offset + done, length - done);
    return done;
}
