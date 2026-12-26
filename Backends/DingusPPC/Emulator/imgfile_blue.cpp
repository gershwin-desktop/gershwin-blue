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
   writes into the header is not kept. */

#include <utils/imgfile.h>

#include <algorithm>
#include <cstring>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

#include "blue.h"

/* The entry of the HFS partition in the header's map, counted in blocks. */
static const size_t HfsEntry = 9 * 512;

class ImgFile::Impl {
public:
    int fd = -1;
    uint64_t size = 0;                  /* of the file */
    std::vector<uint8_t> header;        /* in front of it */
};

ImgFile::ImgFile() : impl(std::make_unique<Impl>()) {}
ImgFile::~ImgFile() { if (impl->fd >= 0) ::close(impl->fd); }

static void put32(std::vector<uint8_t> &to, size_t at, uint32_t value)
{
    for (int i = 0; i < 4; i++)
        to[at + i] = value >> (24 - 8 * i);
}

bool ImgFile::open(const std::string &path)
{
    struct stat st;
    uint8_t mdb[2];

    this->close();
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
    }
    return true;
}

void ImgFile::close()
{
    if (impl->fd >= 0)
        ::close(impl->fd);
    impl->fd = -1;
    impl->size = 0;
    impl->header.clear();
}

uint64_t ImgFile::size() const
{
    return impl->header.size() + impl->size;
}

uint64_t ImgFile::read(void *buf, uint64_t offset, uint64_t length) const
{
    uint8_t *to = static_cast<uint8_t *>(buf);
    uint64_t done = 0;
    const uint64_t front = impl->header.size();

    if (offset < front) {
        done = std::min(length, front - offset);
        memcpy(to, impl->header.data() + offset, done);
    }
    if (done < length) {
        ssize_t n = pread(impl->fd, to + done, length - done, offset + done - front);
        if (n > 0)
            done += n;
    }
    return done;
}

uint64_t ImgFile::write(const void *buf, uint64_t offset, uint64_t length)
{
    const uint8_t *from = static_cast<const uint8_t *>(buf);
    uint64_t done = 0;
    const uint64_t front = impl->header.size();

    if (offset < front) {
        done = std::min(length, front - offset);
        memcpy(impl->header.data() + offset, from, done);
    }
    if (done < length) {
        ssize_t n = pwrite(impl->fd, from + done, length - done, offset + done - front);
        if (n > 0)
            done += n;
    }
    return done;
}
