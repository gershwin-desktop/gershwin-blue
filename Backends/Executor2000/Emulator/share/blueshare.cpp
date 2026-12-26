/*
 * Executor 2000's part of Blue's file sharing.
 *
 * Copyright (c) 2026 Simon Peter
 * SPDX-License-Identifier: GPL-2.0-or-later
 *
 * Follows Common/BlueExtfs.cpp, which does this for the Basilisk II family;
 * the table of extensions is Basilisk II's (C) 1997-2008 Christian Bauer.
 */

#include "blueshare.h"
#include "openfile.h"
#include "plain.h"

#include "BlueMacName.h"
#include "BlueReach.h"

#include <fcntl.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

#include <cstdlib>
#include <cstring>

using namespace Executor;

bool Executor::BlueIsSharedRoot(const fs::path& root)
{
    const char *shared = getenv("BLUE_SHARED");
    boost::system::error_code ec;

    return shared && fs::canonical(shared, ec) == root && !ec;
}

/* The shared folder, resolved */
static const std::string& sharedFolder()
{
    static const std::string folder = [] {
        const char *shared = getenv("BLUE_SHARED");
        char real[PATH_MAX];
        return std::string(shared && realpath(shared, real) ? real : "/");
    }();
    return folder;
}

static fs::path companion(const fs::path& path, const char *folder)
{
    return path.parent_path() / folder / path.filename();
}

/* A helper folder goes with the last thing in it. */
static void removeCompanion(const fs::path& path, const char *folder)
{
    if(unlink(companion(path, folder).c_str()) == 0)
        rmdir((path.parent_path() / folder).c_str());
}

static void moveCompanion(const fs::path& from, const fs::path& to,
                          const char *folder)
{
    const fs::path a = companion(from, folder), b = companion(to, folder);
    struct stat st;

    if(lstat(a.c_str(), &st) != 0)
    {
        unlink(b.c_str()); /* left by a file that is gone */
        return;
    }
    mkdir(b.parent_path().c_str(), 0777);
    if(rename(a.c_str(), b.c_str()) == 0)
        rmdir(a.parent_path().c_str());
}

void Executor::BlueMoveCompanions(const fs::path& from, const fs::path& to)
{
    moveCompanion(from, to, ".finf");
    moveCompanion(from, to, ".rsrc");
}

void Executor::BlueRemoveCompanions(const fs::path& path)
{
    removeCompanion(path, ".finf");
    removeCompanion(path, ".rsrc");
}

/* Nothing is removed from a folder reached through a link inside the shared
   folder: emptying a link would empty what it leads to. */
bool Executor::BlueMayRemove(const fs::path& path)
{
    const std::string folder = path.parent_path().string();
    const std::string& shared = sharedFolder();
    std::string base;

    if(shared != "/")
        base = shared;
    else
        for(int i = 0; i <= BlueReachCount; i++)
        {
            const char *f = BlueReachFolder(i);
            if(f && BlueUnder(folder.c_str(), f) && strlen(f) > base.size())
                base = f;
        }
    if(base.empty() || !BlueUnder(folder.c_str(), base.c_str()))
        return true;

    char root[PATH_MAX], real[PATH_MAX];
    if(!realpath(base.c_str(), root) || !realpath(folder.c_str(), real))
        return false;
    return std::string(real) == root + folder.substr(base.size());
}

std::string Executor::BlueGuestName(const char *host)
{
    char mac[BlueMacNameSize];
    BlueMacName(host, mac);
    return mac;
}

std::string Executor::BlueNewHostName(const std::string& macRoman)
{
    char host[PATH_MAX];
    BlueHostName(macRoman.c_str(), host, sizeof(host));
    return host;
}

std::string Executor::BlueVolumeFolder(uint32_t type)
{
    const char *home = getenv("HOME");

    if(!home || !getenv("BLUE_SHARED") || sharedFolder() != "/")
        return "";

    std::string folder = std::string(home);
    switch(type)
    {
        case 'desk':
            folder += "/Desktop";
            break;
        case 'trsh':
        case 'empt':
            folder += "/Library/ApplicationSupport/Blue/Volume/Trash";
            break;
        case 'temp':
            folder += "/Library/ApplicationSupport/Blue/Volume/Temporary Items";
            break;
        default:
            return "";
    }
    boost::system::error_code ec;
    fs::create_directories(folder, ec);
    return folder;
}

/* Finder information: the 32 bytes of FInfo and FXInfo, as the Mac has them */

static const char FINFO_ATTRIBUTE[] = "user.com.apple.FinderInfo";

static const struct { const char *ext, *type, *creator; } extensions[] = {
    { ".cpt", "PACT", "CPCT" }, { ".doc", "W8BN", "MSWD" },
    { ".xls", "XLS8", "XCEL" }, { ".ppt", "SLD8", "PPT3" },
    { ".psd", "8BPS", "8BIM" }, { ".csv", "TEXT", "XCEL" },
    { ".md", "TEXT", "ttxt" }, { ".Z", "ZIVM", "LZIV" },
    { ".gz", "Gzip", "Gzip" }, { ".hqx", "TEXT", "SITx" },
    { ".bin", "TEXT", "SITx" }, { ".pdf", "PDF ", "CARO" },
    { ".ps", "TEXT", "ttxt" }, { ".sit", "SIT!", "SITx" },
    { ".tar", "TARF", "TAR " }, { ".uu", "TEXT", "SITx" },
    { ".uue", "TEXT", "SITx" }, { ".zip", "ZIP ", "ZIP " },
    { ".8svx", "8SVX", "SNDM" }, { ".aifc", "AIFC", "TVOD" },
    { ".aiff", "AIFF", "TVOD" }, { ".au", "ULAW", "TVOD" },
    { ".mid", "MIDI", "TVOD" }, { ".midi", "MIDI", "TVOD" },
    { ".mp2", "MPG ", "TVOD" }, { ".mp3", "MPEG", "TVOD" },
    { ".wav", "WAVE", "TVOD" }, { ".bmp", "BMPf", "ogle" },
    { ".gif", "GIFf", "ogle" }, { ".lbm", "ILBM", "GKON" },
    { ".ilbm", "ILBM", "GKON" }, { ".jpg", "JPEG", "ogle" },
    { ".jpeg", "JPEG", "ogle" }, { ".pict", "PICT", "ogle" },
    { ".png", "PNGf", "ogle" }, { ".sgi", ".SGI", "ogle" },
    { ".tga", "TPIC", "ogle" }, { ".tif", "TIFF", "ogle" },
    { ".tiff", "TIFF", "ogle" }, { ".htm", "TEXT", "MOSS" },
    { ".html", "TEXT", "MOSS" }, { ".txt", "TEXT", "ttxt" },
    { ".rtf", "TEXT", "MSWD" }, { ".c", "TEXT", "R*ch" },
    { ".C", "TEXT", "R*ch" }, { ".cc", "TEXT", "R*ch" },
    { ".cpp", "TEXT", "R*ch" }, { ".cxx", "TEXT", "R*ch" },
    { ".h", "TEXT", "R*ch" }, { ".hh", "TEXT", "R*ch" },
    { ".hpp", "TEXT", "R*ch" }, { ".hxx", "TEXT", "R*ch" },
    { ".s", "TEXT", "R*ch" }, { ".S", "TEXT", "R*ch" },
    { ".i", "TEXT", "R*ch" }, { ".mpg", "MPEG", "TVOD" },
    { ".mpeg", "MPEG", "TVOD" }, { ".mov", "MooV", "TVOD" },
    { ".fli", "FLI ", "TVOD" }, { ".avi", "VfW ", "TVOD" },
    { ".qxd", "XDOC", "XPR3" }, { ".hfv", "DDim", "ddsk" },
    { ".dsk", "DDim", "ddsk" }, { ".img", "rohd", "ddsk" },
};

static void readFinderInfo(const fs::path& path, uint8_t data[32])
{
    ssize_t n = -1;
    int fd = ::open(companion(path, ".finf").c_str(), O_RDONLY);

    memset(data, 0, 32);
    if(fd >= 0)
    {
        n = ::read(fd, data, 32);
        close(fd);
    }
    if(n < 16)
        n = getxattr(path.c_str(), FINFO_ATTRIBUTE, data, 32);
    if(n >= 16)
        return;

    memset(data, 0, 32);
    data[8] = 0x01; /* has been inited */
    const std::string name = path.filename().string();
    for(const auto& e : extensions)
    {
        size_t len = strlen(e.ext);
        if(name.size() >= len
           && strcasecmp(name.c_str() + name.size() - len, e.ext) == 0)
        {
            memcpy(data, e.type, 4);
            memcpy(data + 4, e.creator, 4);
            break;
        }
    }
}

namespace
{
/* A resource fork, whose file is made when something is written to it and
   removed when it is left empty. */
class ResourceFork : public OpenFile
{
    fs::path file_, data_;
    int8_t permission_;
    bool writable_;
    std::unique_ptr<PlainDataFork> fork_;

    PlainDataFork *fork()
    {
        struct stat st;
        if(!fork_ && stat(file_.c_str(), &st) == 0)
            fork_ = std::make_unique<PlainDataFork>(file_, permission_);
        return fork_.get();
    }

    PlainDataFork *made()
    {
        if(!writable_)
            throw OSErrorException(wrPermErr);
        if(!fork())
        {
            mkdir(file_.parent_path().c_str(), 0777);
            PlainDataFork create(file_, PlainDataFork::create);
        }
        return fork();
    }

public:
    ResourceFork(const fs::path& data, int8_t permission)
        : file_(companion(data, ".rsrc")), data_(data), permission_(permission)
    {
        /* Opening the data fork says what may be done with the file, and
           fails as it should. */
        writable_ = PlainDataFork(data, permission).canWrite();
        fork();
        if(fork_)
            writable_ = fork_->canWrite();
    }

    ~ResourceFork() override
    {
        struct stat st;
        fork_.reset();
        if(writable_ && stat(file_.c_str(), &st) == 0 && st.st_size == 0)
            removeCompanion(data_, ".rsrc");
    }

    size_t getEOF() override { return fork() ? fork_->getEOF() : 0; }

    void setEOF(size_t size) override
    {
        if(size || fork())
            made()->setEOF(size);
    }

    size_t read(size_t offset, void *p, size_t n) override
    {
        return fork() ? fork_->read(offset, p, n) : 0;
    }

    size_t write(size_t offset, void *p, size_t n) override
    {
        return n ? made()->write(offset, p, n) : 0;
    }

    bool canWrite() const override { return writable_; }
};

class BlueRep : public FileRep
{
public:
    explicit BlueRep(FileItem& item) : FileRep(item) {}

    std::unique_ptr<OpenFile> open(int8_t permission) override
    {
        return std::make_unique<PlainDataFork>(item_.path(), permission);
    }

    std::unique_ptr<OpenFile> openRF(int8_t permission) override
    {
        return std::make_unique<ResourceFork>(item_.path(), permission);
    }

    void getInfo(ItemInfo& info) override
    {
        uint8_t data[32];
        static_assert(sizeof(info.file) == sizeof(data));
        readFinderInfo(item_.path(), data);
        memcpy(&info.file, data, sizeof(data));
    }

    void setInfo(const ItemInfo& info) override
    {
        const fs::path& path = item_.path();
        uint8_t data[32], now[32];

        /* A file nothing is told about is left as it is. */
        readFinderInfo(path, now);
        memcpy(data, &info.file, sizeof(data));
        if(memcmp(data, now, sizeof(data)) == 0)
            return;

        if(setxattr(path.c_str(), FINFO_ATTRIBUTE, data, sizeof(data), 0) == 0)
        {
            removeCompanion(path, ".finf");
            return;
        }
        mkdir((path.parent_path() / ".finf").c_str(), 0777);
        int fd = ::open(companion(path, ".finf").c_str(),
                        O_WRONLY | O_CREAT, 0666);
        if(fd < 0)
            throw hostError(errno);
        ssize_t n = ::write(fd, data, sizeof(data));
        int error = errno;
        close(fd);
        if(n != sizeof(data))
            throw hostError(error);
    }

    void remove() override
    {
        if(!BlueMayRemove(item_.path()))
            throw OSErrorException(permErr);
        fs::remove(item_.path());
        BlueRemoveCompanions(item_.path());
    }

    void move(const fs::path& newPath) override
    {
        const fs::path old = item_.path();
        FileRep::move(newPath);
        BlueMoveCompanions(old, newPath);
    }
};
}

bool BlueItemFactory::isHidden(const fs::directory_entry& e)
{
    const std::string name = e.path().filename().string();

    return name.empty() || name[0] == '.'
        || !BlueReachable(shared_.c_str(), e.path().c_str());
}

FileRepPtr BlueItemFactory::createRepForFile(ItemCache&, FileItem& item,
    const fs::directory_entry&, ProbeTrace&)
{
    return std::make_shared<BlueRep>(item);
}

/* Never empties a file that is there. */
void BlueItemFactory::createFile(const fs::path& newPath)
{
    const std::string name = newPath.filename().string();

    if(name.empty() || name[0] == '.')
        throw OSErrorException(bdNamErr);
    if(!BlueReachable(shared_.c_str(), newPath.c_str()))
        throw OSErrorException(permErr);
    PlainDataFork data(newPath, PlainDataFork::create);
}
