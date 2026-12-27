# Previous backend

Runs the system software of the 68030 and 68040 workstations that
[Previous](https://sourceforge.net/projects/previous/) emulates. It is not
built by default: add `Previous` to the `BACKENDS` line of the top
`GNUmakefile`, or run `make BACKENDS="SheepRazor Previous"`.

Building it also needs `libsdl3-dev`, `libpng-dev`, `zlib1g-dev` and `cmake`.

## What differs from the other backends

The guest is one screen of 1120x832 in one window, with its own menus, unless
separate windows are set up (below). There are no menus in Gershwin's menu bar,
no opening of files or dropping them on the guest, and no disk and CD library.

- Disk images of your own go into
  `Library/Application Support/Blue/Previous/Disks` (made at the first start)
  and are attached when the environment starts, in the order of their names; a
  link there to an image elsewhere will do. `.iso`, `.cdr` and `.toast` are
  CD-ROMs, read-only. Images of 720K, 1.44 MB or 2.88 MB are floppies, one of
  them, on a NeXTstation (not NeXTSTEP 1.0a). Other `.dsk`, `.img`, `.ima`,
  `.hd`, `.hda`, `.hdd`, `.hfv` and `.raw` files are SCSI disks, which the
  guest writes to unless the file is read-only. Six CDs and disks at most.
  Compressed, DiskCopy and raw 2352-byte images are not understood. For a
  disk that NeXTSTEP cannot read, a new empty one for instance, it offers
  **Initialize**, which erases it, or **Ignore**; while that question is open,
  shutting down waits.

- The host's files are under `/Net/nfs` in the guest: all of `/`, without the
  system's folders (`Common/BlueReach.h`), or the folder chosen in Preferences.
- The guest's pointer follows yours over its window.
- There is one mouse button.
- The guest runs at variable speed: its programs are as fast as your computer
  allows, not held to the NeXT's clock. The kernel still runs at that clock.
- Blue asks before it downloads a ROM and a disk for the chosen system. The
  disks are 1 to 2 GB once unpacked, and what the guest writes stays in them.

## Separate windows

Each window, menu and Dock tile of the guest can be a window of its own on
your desktop. The guest has to tell where they are, so this is set up once
for each system, inside the guest. Open `Terminal` there and run:

    su root -c "sh /Net/nfs/home/YOU/Library/ApplicationSupport/Blue/Previous/setup-windows.sh"

with `YOU` your user name, then restart the environment. The same command with
` remove` after the script's name, inside the quotes, undoes it. Tried with
NeXTSTEP 3.3 only.

It is not as smooth as the single screen:

- Where the windows are is learned once a second, so a window or submenu that
  opens or moves shows up that much later.
- What one window covers of another shows as it was last seen.
- The windows have no titles for Gershwin's window overview, and the guest's
  programs have no menus or Dock icons of their own in Gershwin.
- They stay within an area of 1120x832 at the top left of your screen.

Booting, the login panel and shutting down show as the whole screen, and so
does everything if the helper in the guest stops. It needs the shared folder
to contain `~/Library`.

## Updating Previous

Previous is developed in Subversion on SourceForge. The submodule `previous/` is
[rhetorica/previous](https://github.com/rhetorica/previous), an unofficial
nightly mirror of it on GitHub, at revision 1858 (version 4.5). It is never
edited: the build applies `patches/` to a copy. To move to a newer one:

    git -C Backends/Previous/previous fetch
    git -C Backends/Previous/previous checkout <commit>
    make BACKENDS=Previous

Each commit of the mirror names its Subversion revision.

If the patch no longer applies, the build says so; redo it against the new
sources and save it again with `git diff`.

## License

Previous is under the GNU General Public License, version 2 or later, and so is
`Emulator/`, which is built into it. They make up the emulator's own process,
`blue-emulator`, with `libprevious.so`. `PreviousBackend.m`, which runs in Blue,
is under the BSD 2-Clause License, as Blue.
Its NeXTdimension graphics board is left out of the build, because the i860
emulator it needs is licensed for non-commercial use only. The ROM images that
Previous's sources carry are left out of the build and are not part of Blue.
