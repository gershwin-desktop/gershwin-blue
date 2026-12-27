# Executor 2000 backend

[Executor 2000](https://github.com/autc04/executor) reimplements the classic
68k system, so this backend needs no ROM, no disk and no download.  It is not
built by default: add `Executor2000` to the `BACKENDS` line of Blue's
`GNUmakefile`.

Building it needs CMake, Ruby, Perl, Bison, the Boost filesystem, program
options and JSON development files, and ALSA's.

The emulator runs as a process of its own (in the bundle's Resources), not
inside Blue; `Emulator/blue_shm.h` says why and how the two talk.

Each guest window is a Gershwin window, the program's menus are in Gershwin's
menu bar under its name, and the running program has its Dock icon.  The guest
sees two volumes: the shared one and "Blue System", which holds its System
Folder.  It runs one program at a time: start programs by opening them in its
file browser, whose windows come back when the program quits.

To see the guest's whole screen in one window instead, as some games may
need:

    defaults write Blue BlueExecutorWholeScreen YES

### How the windows are reported

`Emulator/front/windows.cpp` reads the guest's window list and open menus on
the emulator's thread and keeps a picture of each window, what another one
covers as last seen.  Menus of the menu bar are left out of the pictures, as
Blue shows them itself; a pop-up menu is a window of its own.  Menus and
window records are read straight from Executor's memory
(`process_vm_readv`), as with the other backends.

## Disk images

Disk images of your own go into
`Library/Application Support/Blue/Executor2000/Disks` (made at the first
start) and are mounted when the environment starts; a link there to an image
elsewhere will do. Executor reads only the Macintosh's HFS: floppy and hard
disk images, bare or with a partition map, and DiskCopy 4.2 images without
tags. Other files, among them ISO 9660 CDs and 400K (MFS) floppies, are left
out, as is a file whose path has a `:` or `;`. The guest writes to the image
unless the file is read-only, and Executor may be ended without saving what it
still holds, so work on a copy of anything that matters.

## Shared files

The guest works on your own files, in place.  The shared volume is kept as by
Blue's other backends (see "Shared files" in `../README.md`): all of "/"
appears as "Gershwin" with the system's folders hidden, resource forks are in
`.rsrc` folders, Finder information is in the `user.com.apple.FinderInfo`
attribute (or `.finf` folders), and names are those of `BlueMacName.h`.  Dot
files are hidden and never removed: a folder that only looks empty is not
deleted.  `Emulator/share/` (GPL 2 or later) does this inside Executor's File
Manager.  There is no desktop or Trash to see, as Executor has none of its own;
programs that ask for those folders get your own `Desktop`, and a Trash and a
temporary folder under `~/Library/ApplicationSupport/Blue/Volume`.

A previous build saved resource forks in `~/Shared` as `%name` files.  Those
are now ordinary files, so such a document or program lacks its resource fork
until `%name` is converted.

Text copied on the host pastes into the guest.  Text copied in the guest
reaches the host after Command-C or Command-X, not after a menu's Copy when the
program keeps a clipboard of its own.  Quit ends a program that asks whether to
save after five seconds, losing what was not saved.

Not offered: opening a file from Gershwin, disks and CDs from the library or
while it runs, system versions, network, PowerPC-only programs, and the guest's
own pointer shapes.

## Known problems

A window that was covered when it appeared shows white where it was covered
until it is brought to the front.

A dialog of a game whose window covers the whole screen can be drawn behind
that window by the window manager, although it is stacked in front; the
whole-screen view shows it.

A large word processor tried here starts only once: after it has written its
preferences, Executor crashes when it is started again, and Blue quits.  The
unpatched Executor does the same.  Deleting what it wrote in
`vm/.executor/System Folder/Preferences`, in the backend's folder, helps.

## Updating Executor

    git -C Backends/Executor2000/executor fetch
    git -C Backends/Executor2000/executor checkout <new version>
    make

If a patch no longer applies, the build names it.

## License

The files that run inside Blue (the bundle's class and `Emulator/client.*`
and `blue_shm.h`) are BSD-2-Clause; the front end in `Emulator/front/` and
the file sharing in `Emulator/share/`, which are built into the emulator, are
GPL 2 or later.

Executor is under an MIT style license (see its `COPYING`); the debugger built
into it, cxmon, is GPL 2 or later, so the program as built is too.
