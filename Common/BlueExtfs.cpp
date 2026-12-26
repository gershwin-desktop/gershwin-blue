/*
 *  BlueExtfs.cpp - MacOS file system for access native file system access, Unix specific stuff
 *
 *  Blue's version of extfs_unix.cpp, put in its place when an emulator of
 *  the Basilisk II family is built: names are converted between UTF-8 and
 *  MacRoman, Finder information is kept in extended attributes, files
 *  behind a symbolic link are not removed, only what BlueReach.h allows can be
 *  touched, and the desktop and Trash of a shared "/" are kept in the user's
 *  home.
 *
 *  Basilisk II (C) 1997-2008 Christian Bauer
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 *
 *  This program is distributed in the hope that it will be useful,
 *  but WITHOUT ANY WARRANTY; without even the implied warranty of
 *  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *  GNU General Public License for more details.
 *
 *  You should have received a copy of the GNU General Public License
 *  along with this program; if not, write to the Free Software
 *  Foundation, Inc., 59 Temple Place, Suite 330, Boston, MA  02111-1307  USA
 */

#include <sys/types.h>
#include <sys/stat.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <dirent.h>
#include <errno.h>
#include <utime.h>
#include <limits.h>
#include <string.h>
#include <strings.h>
#ifdef __linux__
#include <sys/xattr.h>
#endif

#include "sysdeps.h"
#include "extfs.h"
#include "extfs_defs.h"
#include "prefs.h"
#include "BlueMacName.h"
#include "BlueReach.h"

#define DEBUG 0
#include "debug.h"


// Default Finder flags
const uint16 DEFAULT_FINDER_FLAGS = kHasBeenInited;


/*
 *  Initialization
 */

void extfs_init(void)
{
}


/*
 *  Deinitialization
 */

void extfs_exit(void)
{
}


/*
 *  Add component to path name
 */

void add_path_component(char *path, const char *component)
{
	int l = strlen(path);
	if (l < MAX_PATH_LENGTH-1 && path[l-1] != '/') {
		path[l] = '/';
		path[l+1] = 0;
	}
	strncat(path, component, MAX_PATH_LENGTH-1 - strlen(path));
}


// The shared folder, without a slash at its end
static const char *shared_folder(void)
{
	static char folder[MAX_PATH_LENGTH];
	const char *path = PrefsFindString("extfs");
	snprintf(folder, sizeof(folder), "%s", path ? path : "/");
	for (size_t n = strlen(folder); n > 1 && folder[n - 1] == '/'; n--)
		folder[n - 1] = 0;
	return folder;
}

// Make a folder and those above it
static void make_folders(const char *path)
{
	char folder[MAX_PATH_LENGTH];
	snprintf(folder, sizeof(folder), "%s", path);
	for (char *slash = strchr(folder + 1, '/'); slash; slash = strchr(slash + 1, '/')) {
		*slash = 0;
		mkdir(folder, 0700);
		*slash = '/';
	}
	mkdir(folder, 0700);
}

/*
 *  The Mac keeps a desktop, a Trash and more at the top of each volume, where
 *  nothing of the user's can be written in "/".  The desktop is the user's
 *  own, the rest is kept with Blue's files.
 */

static bool volume_item(const char *name, char *path)
{
	static const char *const items[] = {
		"Trash", "Temporary Items", "Cleanup At Startup", "Network Trash Folder",
		"Desktop", "Desktop DB", "Desktop DF", "TheVolumeSettingsFolder",
		"OpenFolderListDF\r", NULL
	};
	const char *home = getenv("HOME");
	if (home == NULL)
		return false;
	if (!strcmp(name, "Desktop Folder")) {
		snprintf(path, MAX_PATH_LENGTH, "%s/Desktop", home);
		make_folders(path);
		return true;
	}
	for (int i = 0; items[i]; i++)
		if (!strcmp(name, items[i])) {
			char folder[MAX_PATH_LENGTH];
			snprintf(folder, sizeof(folder), "%s/Library/ApplicationSupport/Blue/Volume", home);
			make_folders(folder);
			snprintf(path, MAX_PATH_LENGTH, "%s/%s", folder, name);
			return true;
		}
	return false;
}

/*
 *  Add the name of a file or folder the guest asks for to "path".  What the
 *  guest may not touch becomes a path at which nothing is or can be made.
 */

void extfs_append(char *path, const char *name)
{
	const char *shared = shared_folder();
	if (!strcmp(shared, "/") && !strcmp(path, "/") && volume_item(name, path))
		return;
	add_path_component(path, name);
	if (name[0] == '.' || !BlueReachable(shared, path))
		strcpy(path, "/dev/null/unreachable");
}

// Whether "name" in "folder" is among the things the guest is shown there
bool extfs_listed(const char *folder, const char *name)
{
	// Directories are read once for each item in them, so most take no
	// more than a look at the item itself
	static char last[MAX_PATH_LENGTH];
	static bool plain;
	if (name[0] == '.')
		return false;
	char path[MAX_PATH_LENGTH];
	snprintf(path, sizeof(path), "%s/%s", strcmp(folder, "/") ? folder : "", name);
	struct stat st;
	if (stat(path, &st) < 0)		// A link that leads nowhere
		return false;
	const char *shared = shared_folder();
	if (strcmp(folder, last)) {
		char real[PATH_MAX];
		plain = realpath(folder, real) != NULL && BlueReachable(shared, folder)
			&& (strcmp(shared, "/") || BlueShownInRoot(real, 0));
		snprintf(last, sizeof(last), "%s", folder);
	}
	if (plain && lstat(path, &st) == 0 && (S_ISREG(st.st_mode) || S_ISDIR(st.st_mode)))
		return true;
	return BlueReachable(shared, path);
}


/*
 *  Finder info and resource forks are kept in helper files
 *
 *  Finder info:
 *    /path/.finf/file
 *  Resource fork:
 *    /path/.rsrc/file
 *
 *  The .finf files store a FInfo/DInfo, followed by a FXInfo/DXInfo
 *  (16+16 bytes)
 */

static void make_helper_path(const char *src, char *dest, const char *add, bool only_dir = false)
{
	dest[0] = 0;

	// Get pointer to last component of path
	const char *last_part = strrchr(src, '/');
	if (last_part)
		last_part++;
	else
		last_part = src;

	// Copy everything before
	strncpy(dest, src, last_part-src);
	dest[last_part-src] = 0;

	// Add additional component
	strncat(dest, add, MAX_PATH_LENGTH-1 - strlen(dest));

	// Add last component
	if (!only_dir)
		strncat(dest, last_part, MAX_PATH_LENGTH-1 - strlen(dest));
}

static int create_helper_dir(const char *path, const char *add)
{
	char helper_dir[MAX_PATH_LENGTH];
	make_helper_path(path, helper_dir, add, true);
	if (helper_dir[strlen(helper_dir) - 1] == '/')	// Remove trailing "/"
		helper_dir[strlen(helper_dir) - 1] = 0;
	return mkdir(helper_dir, 0777);
}

static int open_helper(const char *path, const char *add, int flag)
{
	char helper_path[MAX_PATH_LENGTH];
	make_helper_path(path, helper_path, add);

	if ((flag & O_ACCMODE) == O_RDWR || (flag & O_ACCMODE) == O_WRONLY)
		flag |= O_CREAT;
	int fd = open(helper_path, flag, 0666);
	if (fd < 0) {
		if (errno == ENOENT && (flag & O_CREAT)) {
			// One path component was missing, probably the helper
			// directory. Try to create it and re-open the file.
			int ret = create_helper_dir(path, add);
			if (ret < 0)
				return ret;
			fd = open(helper_path, flag, 0666);
		}
	}
	return fd;
}

static int open_finf(const char *path, int flag)
{
	return open_helper(path, ".finf/", flag);
}

static int open_rsrc(const char *path, int flag)
{
	return open_helper(path, ".rsrc/", flag);
}


static void remove_helper(const char *path, const char *add)
{
	char helper_path[MAX_PATH_LENGTH];
	make_helper_path(path, helper_path, add);
	if (remove(helper_path) == 0) {
		make_helper_path(path, helper_path, add, true);
		rmdir(helper_path);
	}
}

// The extended attribute Gershwin's file manager keeps Finder info in, so
// that it goes where the file is copied or moved
static const char FINFO_ATTRIBUTE[] = "user.com.apple.FinderInfo";

static ssize_t read_finfo_attribute(const char *path, uint8 *data)
{
#ifdef __linux__
	return getxattr(path, FINFO_ATTRIBUTE, data, 32);
#else
	return -1;
#endif
}

static bool write_finfo_attribute(const char *path, const uint8 *data)
{
#ifdef __linux__
	return setxattr(path, FINFO_ATTRIBUTE, data, 32, 0) == 0;
#else
	return false;
#endif
}


/*
 *  Get/set finder info for file/directory specified by full path
 */

struct ext2type {
	const char *ext;
	uint32 type;
	uint32 creator;
};

static const ext2type e2t_translation[] = {
	{".cpt", FOURCC('P','A','C','T'), FOURCC('C','P','C','T')},
	{".doc", FOURCC('W','8','B','N'), FOURCC('M','S','W','D')},
	{".xls", FOURCC('X','L','S','8'), FOURCC('X','C','E','L')},
	{".ppt", FOURCC('S','L','D','8'), FOURCC('P','P','T','3')},
	{".psd", FOURCC('8','B','P','S'), FOURCC('8','B','I','M')},
	{".csv", FOURCC('T','E','X','T'), FOURCC('X','C','E','L')},
	{".md", FOURCC('T','E','X','T'), FOURCC('t','t','x','t')},
	{".Z", FOURCC('Z','I','V','M'), FOURCC('L','Z','I','V')},
	{".gz", FOURCC('G','z','i','p'), FOURCC('G','z','i','p')},
	{".hqx", FOURCC('T','E','X','T'), FOURCC('S','I','T','x')},
	{".bin", FOURCC('T','E','X','T'), FOURCC('S','I','T','x')},
	{".pdf", FOURCC('P','D','F',' '), FOURCC('C','A','R','O')},
	{".ps", FOURCC('T','E','X','T'), FOURCC('t','t','x','t')},
	{".sit", FOURCC('S','I','T','!'), FOURCC('S','I','T','x')},
	{".tar", FOURCC('T','A','R','F'), FOURCC('T','A','R',' ')},
	{".uu", FOURCC('T','E','X','T'), FOURCC('S','I','T','x')},
	{".uue", FOURCC('T','E','X','T'), FOURCC('S','I','T','x')},
	{".zip", FOURCC('Z','I','P',' '), FOURCC('Z','I','P',' ')},
	{".8svx", FOURCC('8','S','V','X'), FOURCC('S','N','D','M')},
	{".aifc", FOURCC('A','I','F','C'), FOURCC('T','V','O','D')},
	{".aiff", FOURCC('A','I','F','F'), FOURCC('T','V','O','D')},
	{".au", FOURCC('U','L','A','W'), FOURCC('T','V','O','D')},
	{".mid", FOURCC('M','I','D','I'), FOURCC('T','V','O','D')},
	{".midi", FOURCC('M','I','D','I'), FOURCC('T','V','O','D')},
	{".mp2", FOURCC('M','P','G',' '), FOURCC('T','V','O','D')},
	{".mp3", FOURCC('M','P','E','G'), FOURCC('T','V','O','D')},
	{".wav", FOURCC('W','A','V','E'), FOURCC('T','V','O','D')},
	{".bmp", FOURCC('B','M','P','f'), FOURCC('o','g','l','e')},
	{".gif", FOURCC('G','I','F','f'), FOURCC('o','g','l','e')},
	{".lbm", FOURCC('I','L','B','M'), FOURCC('G','K','O','N')},
	{".ilbm", FOURCC('I','L','B','M'), FOURCC('G','K','O','N')},
	{".jpg", FOURCC('J','P','E','G'), FOURCC('o','g','l','e')},
	{".jpeg", FOURCC('J','P','E','G'), FOURCC('o','g','l','e')},
	{".pict", FOURCC('P','I','C','T'), FOURCC('o','g','l','e')},
	{".png", FOURCC('P','N','G','f'), FOURCC('o','g','l','e')},
	{".sgi", FOURCC('.','S','G','I'), FOURCC('o','g','l','e')},
	{".tga", FOURCC('T','P','I','C'), FOURCC('o','g','l','e')},
	{".tif", FOURCC('T','I','F','F'), FOURCC('o','g','l','e')},
	{".tiff", FOURCC('T','I','F','F'), FOURCC('o','g','l','e')},
	{".htm", FOURCC('T','E','X','T'), FOURCC('M','O','S','S')},
	{".html", FOURCC('T','E','X','T'), FOURCC('M','O','S','S')},
	{".txt", FOURCC('T','E','X','T'), FOURCC('t','t','x','t')},
	{".rtf", FOURCC('T','E','X','T'), FOURCC('M','S','W','D')},
	{".c", FOURCC('T','E','X','T'), FOURCC('R','*','c','h')},
	{".C", FOURCC('T','E','X','T'), FOURCC('R','*','c','h')},
	{".cc", FOURCC('T','E','X','T'), FOURCC('R','*','c','h')},
	{".cpp", FOURCC('T','E','X','T'), FOURCC('R','*','c','h')},
	{".cxx", FOURCC('T','E','X','T'), FOURCC('R','*','c','h')},
	{".h", FOURCC('T','E','X','T'), FOURCC('R','*','c','h')},
	{".hh", FOURCC('T','E','X','T'), FOURCC('R','*','c','h')},
	{".hpp", FOURCC('T','E','X','T'), FOURCC('R','*','c','h')},
	{".hxx", FOURCC('T','E','X','T'), FOURCC('R','*','c','h')},
	{".s", FOURCC('T','E','X','T'), FOURCC('R','*','c','h')},
	{".S", FOURCC('T','E','X','T'), FOURCC('R','*','c','h')},
	{".i", FOURCC('T','E','X','T'), FOURCC('R','*','c','h')},
	{".mpg", FOURCC('M','P','E','G'), FOURCC('T','V','O','D')},
	{".mpeg", FOURCC('M','P','E','G'), FOURCC('T','V','O','D')},
	{".mov", FOURCC('M','o','o','V'), FOURCC('T','V','O','D')},
	{".fli", FOURCC('F','L','I',' '), FOURCC('T','V','O','D')},
	{".avi", FOURCC('V','f','W',' '), FOURCC('T','V','O','D')},
	{".qxd", FOURCC('X','D','O','C'), FOURCC('X','P','R','3')},
	{".hfv", FOURCC('D','D','i','m'), FOURCC('d','d','s','k')},
	{".dsk", FOURCC('D','D','i','m'), FOURCC('d','d','s','k')},
	{".img", FOURCC('r','o','h','d'), FOURCC('d','d','s','k')},
	{NULL, 0, 0}	// End marker
};

void get_finfo(const char *path, uint32 finfo, uint32 fxinfo, bool is_dir)
{
	// Set default finder info
	Mac_memset(finfo, 0, SIZEOF_FInfo);
	if (fxinfo)
		Mac_memset(fxinfo, 0, SIZEOF_FXInfo);
	WriteMacInt16(finfo + fdFlags, DEFAULT_FINDER_FLAGS);
	WriteMacInt32(finfo + fdLocation, (uint32)-1);

	// Read the Finder info file, or else the attribute
	uint8 data[32];
	ssize_t actual = -1;
	int fd = open_finf(path, O_RDONLY);
	if (fd >= 0) {
		actual = read(fd, data, sizeof(data));
		close(fd);
	}
	if (actual < SIZEOF_FInfo)
		actual = read_finfo_attribute(path, data);
	if (actual >= SIZEOF_FInfo) {
		memcpy(Mac2HostAddr(finfo), data, SIZEOF_FInfo);
		if (fxinfo && actual >= SIZEOF_FInfo + SIZEOF_FXInfo)
			memcpy(Mac2HostAddr(fxinfo), data + SIZEOF_FInfo, SIZEOF_FXInfo);
		return;
	}

	// No Finder info file, translate file name extension to MacOS type/creator
	if (!is_dir) {
		int path_len = strlen(path);
		for (int i=0; e2t_translation[i].ext; i++) {
			int ext_len = strlen(e2t_translation[i].ext);
			if (path_len < ext_len)
				continue;
			if (!strcasecmp(path + path_len - ext_len, e2t_translation[i].ext)) {
				WriteMacInt32(finfo + fdType, e2t_translation[i].type);
				WriteMacInt32(finfo + fdCreator, e2t_translation[i].creator);
				break;
			}
		}
	}
}

void set_finfo(const char *path, uint32 finfo, uint32 fxinfo, bool is_dir)
{
	struct utimbuf times;
	times.actime = MacTimeToTime(ReadMacInt32(finfo - ioFlFndrInfo + ioFlCrDat));
	times.modtime = MacTimeToTime(ReadMacInt32(finfo - ioFlFndrInfo + ioFlMdDat));

	if (utime(path, &times) < 0) {
		D(bug("utime failed on %s\n", path));
	}

	// What is there stays where only part is given
	uint8 data[32];
	memset(data, 0, sizeof(data));
	int fd = open_finf(path, O_RDONLY);
	ssize_t actual = -1;
	if (fd >= 0) {
		actual = read(fd, data, sizeof(data));
		close(fd);
	}
	if (actual < SIZEOF_FInfo)
		read_finfo_attribute(path, data);
	memcpy(data, Mac2HostAddr(finfo), SIZEOF_FInfo);
	if (fxinfo)
		memcpy(data + SIZEOF_FInfo, Mac2HostAddr(fxinfo), SIZEOF_FXInfo);

	if (write_finfo_attribute(path, data)) {
		remove_helper(path, ".finf/");
		return;
	}
	fd = open_finf(path, O_RDWR);
	if (fd < 0)
		return;
	if (write(fd, data, sizeof(data)) < 0) {
		D(bug("writing Finder info failed on %s\n", path));
	}
	close(fd);
}


/*
 *  Resource fork emulation functions
 */

uint32 get_rfork_size(const char *path)
{
	// Open resource file
	int fd = open_rsrc(path, O_RDONLY);
	if (fd < 0)
		return 0;

	// Get size
	off_t size = lseek(fd, 0, SEEK_END);
	
	// Close file and return size
	close(fd);
	return size < 0 ? 0 : size;
}

int open_rfork(const char *path, int flag)
{
	return open_rsrc(path, flag);
}

void close_rfork(const char *path, int fd)
{
	struct stat st;
	bool empty = fd >= 0 && (fcntl(fd, F_GETFL) & O_ACCMODE) != O_RDONLY
		&& fstat(fd, &st) == 0 && st.st_size == 0;
	close(fd);
	if (empty)
		remove_helper(path, ".rsrc/");
}


/*
 *  Read "length" bytes from file to "buffer",
 *  returns number of bytes read (or -1 on error)
 */

ssize_t extfs_read(int fd, void *buffer, size_t length)
{
	return read(fd, buffer, length);
}


/*
 *  Write "length" bytes from "buffer" to file,
 *  returns number of bytes written (or -1 on error)
 */

ssize_t extfs_write(int fd, void *buffer, size_t length)
{
	return write(fd, buffer, length);
}


/*
 *  Whether the folder "path" is in is reached through a symbolic link inside
 *  the shared folder.  The Finder empties a folder before removing it, which
 *  through a link would empty whatever the link leads to.
 */

static bool behind_link(const char *path)
{
	const char *slash = strrchr(path, '/');
	if (slash == NULL || slash == path)
		return false;
	char folder[MAX_PATH_LENGTH];
	snprintf(folder, sizeof(folder), "%.*s", (int)(slash - path), path);

	// Links that are part of the system, such as to the home folder itself,
	// are above where this starts looking
	const char *shared = shared_folder();
	const char *base = NULL;
	if (strcmp(shared, "/")) {
		if (BlueUnder(folder, shared))
			base = shared;
	} else {
		for (int i = 0; i <= BlueReachCount; i++) {
			const char *f = BlueReachFolder(i);
			if (f && BlueUnder(folder, f) && (base == NULL || strlen(f) > strlen(base)))
				base = f;
		}
	}
	if (base == NULL)
		return false;

	char root[PATH_MAX], real[PATH_MAX], expected[PATH_MAX + MAX_PATH_LENGTH];
	if (realpath(base, root) == NULL || realpath(folder, real) == NULL)
		return true;
	snprintf(expected, sizeof(expected), "%s%s", root, folder + strlen(base));
	return strcmp(real, expected) != 0;
}


/*
 *  Remove file/directory (and associated helper files),
 *  returns false on error (and sets errno)
 */

bool extfs_remove(const char *path)
{
	if (behind_link(path)) {
		errno = EACCES;
		return false;
	}
	if (remove(path) < 0) {
		if (errno != EISDIR && errno != ENOTEMPTY)
			return false;
		// The helper folders in it may be all that is left
		char helper_path[MAX_PATH_LENGTH];
		snprintf(helper_path, sizeof(helper_path), "%s/.finf", path);
		rmdir(helper_path);
		snprintf(helper_path, sizeof(helper_path), "%s/.rsrc", path);
		rmdir(helper_path);
		if (rmdir(path) < 0)
			return false;
	}
	remove_helper(path, ".finf/");
	remove_helper(path, ".rsrc/");
	return true;
}


/*
 *  Rename/move file/directory (and associated helper files),
 *  returns false on error (and sets errno)
 */

static void rename_helper(const char *old_path, const char *new_path, const char *add)
{
	char old_helper_path[MAX_PATH_LENGTH], new_helper_path[MAX_PATH_LENGTH];
	make_helper_path(old_path, old_helper_path, add);
	make_helper_path(new_path, new_helper_path, add);
	if (access(old_helper_path, F_OK)) {
		remove(new_helper_path);
		return;
	}
	create_helper_dir(new_path, add);
	if (rename(old_helper_path, new_helper_path) == 0) {
		make_helper_path(old_path, old_helper_path, add, true);
		rmdir(old_helper_path);
	}
}

bool extfs_rename(const char *old_path, const char *new_path)
{
	if (rename(old_path, new_path) < 0)
		return false;
	int saved_errno = errno;
	rename_helper(old_path, new_path, ".finf/");
	rename_helper(old_path, new_path, ".rsrc/");
	errno = saved_errno;
	return true;
}


// Convert from the host OS filename encoding to MacRoman
const char *host_encoding_to_macroman(const char *filename)
{
	static char name[BlueMacNameSize];
	BlueMacName(filename, name);
	return name;
}

// Convert from MacRoman to host OS filename encoding
const char *macroman_to_host_encoding(const char *filename)
{
	static char name[MAX_PATH_LENGTH];
	BlueHostName(filename, name, sizeof(name));
	return name;
}

// The host's name for what the guest calls "guest_name" in "folder": the
// same in UTF-8, or one that was shortened or changed for the guest
const char *extfs_host_name(const char *folder, const char *guest_name)
{
	static char found[NAME_MAX + 1];
	const char *name = macroman_to_host_encoding(guest_name);
	char path[MAX_PATH_LENGTH];
	struct stat st;
	snprintf(path, sizeof(path), "%s/%s", folder, name);
	if (lstat(path, &st) == 0)
		return name;
	return BlueFindHostName(folder, guest_name, found, sizeof(found)) ? found : name;
}
