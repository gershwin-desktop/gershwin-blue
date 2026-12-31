# Blue

The Blue Environment for Gershwin: programs for earlier PowerPC and 68k
desktop systems beside native ones. It is an early prototype.

## Building

    make
    sudo make install

The one `GNUmakefile` at the top builds everything, fetching each backend's
submodule the first time.

This needs GNUstep Make, AppKit, Xlib, ALSA (`libasound2-dev`), autoconf, `file` and
a C++ compiler, and `curl` and its development files
(`libcurl4-openssl-dev`), and zlib (`zlib1g-dev`). MacPhoenixExecutor also needs
CMake and `unzip`, and downloads the Skia drawing library at its first build.

## Backends

What runs the environment is a backend: a bundle of its own inside
`Blue.app/Resources/Backends`. Which ones are built is set by the `BACKENDS`
line in `GNUmakefile`, and SheepRazor and MacPhoenixExecutor are by default;
SheepRazor is the one Blue starts with. Each name is a
directory in `Backends/`, with a `GNUmakefile` that builds `<name>.backend`. To
add another, put it on that line: `BACKENDS ?= SheepRazor MacPhoenixExecutor BasiliskII`.

| Backend | Guests | Emulator |
| --- | --- | --- |
| SheepRazor | PowerPC | [SheepRazor](https://github.com/ibraud/SheepRazor) |
| BasiliskII | 68k | [Basilisk II](https://github.com/kanjitalk755/macemu) |
| Previous | 68030 and 68040 workstations | [Previous](https://sourceforge.net/projects/previous/) |
| MiniVMac | 68000, System 6 and older | [Mini vMac](https://github.com/mihaip/minivmac) |
| DingusPPC | PowerPC, a whole G3 computer | [DingusPPC](https://github.com/dingusdev/dingusppc) |
| Executor2000 | 68k, without a ROM or disk | [Executor 2000](https://github.com/autc04/executor) |
| MacPhoenix | 68k | [MacPhoenix](https://github.com/sirmick/mac-phoenix), its machine with a ROM |
| MacPhoenixExecutor | programs, without a ROM | [MacPhoenix](https://github.com/sirmick/mac-phoenix), its Executor |

SheepRazor starts 9.0.4, 9.0, 8.6, 8.5, 7.5.5 or 7.5.3, DingusPPC 9.2.2 to
8.5, Basilisk II 8.1 down to 7.0 and Mini vMac 6.0.8 down to 1.0, chosen in
Preferences and used from the next
start. Where more than one built backend starts a system, **Runs on** there
chooses which. Each is downloaded when first chosen and has a disk
of its own.

MiniVMac starts System 1.0 to 6.0.8 in black and white. Before 2.1 there is no
shared disk and no library, and before 2.0 no Shut Down, so quit programs
yourself first. 7.1 and 7.1.1 get a smaller screen than the others.

Its windows and menus are separate as with the others, but it cannot open files
from outside, has no network, and the clipboard goes one way, out of the
environment. It gets a copy of `~/Shared` as a disk called "Shared", which
**Open Disk** in the Blue menu opens; changes come back at shut down, a file
changed on both sides is kept as both, and line ends are not converted. The desktop and its icons are in **Show
Blue Environment** in Preferences: a new disk's window is not opened by
itself, so open it there.

MacPhoenix starts 8.1 down to 7.0 from a ROM and a disk, like Basilisk II, but
is given only `~/Shared` (a volume called Host), has no removable drives or
library, and does not beep. It runs at the classic resolution, scaled by whole
pixels.

MacPhoenixExecutor runs programs without the classic system, either on its own
("Executor", no download) or with the System and Finder of a 7.5.5 disk
("Executor with System 7.5.5"). It draws at the screen's own resolution: with a
UI scale factor, text set in outline fonts and window controls are sharp.
Executor's own system has bitmap fonts, so this shows mainly with 7.5.5. Its
network extensions are removed from that disk's System folder, as they keep it
from shutting down.

Neither needs Qt.

With more than one built in, Preferences chooses between them, and the choice
is used from the next start. Each backend keeps its files in a folder of its
own (see Several environments at once, below).

A backend is a bundle whose principal class adopts `BlueBackend`
(`Common/BlueBackend.h`) and which reaches its emulator through the calls in
`Common/BlueEmu.h`. Blue knows nothing else about it.
[Backends/README.md](Backends/README.md) says how to add one.

## Running

If the system ROM or disk image are missing from
`Library/Application Support/Blue/<backend>`, Blue asks before downloading them from a
third-party web archive. Neither is part of this repository. A download that
was stopped goes on where it was. What came for a system disk is kept beside it
(`<disk>.original`), so **Reset Disk...** in Preferences can put a fresh disk in
its place without the network; the old one goes to the Trash.

If the environment stops by itself, Blue says so and offers to restart it or to
reset the disk. After five minutes in the background the environment is paused,
until Blue is used again, unless it is playing sound or moving data; **Pause when
not in use** in Preferences switches that off. When the programs in it stop
answering, Blue asks whether to wait or to force a restart (SheepRazor and
BasiliskII). What happened is in `Blue.log` in the backend's folder, with the
run before kept; **Show Log** in Preferences opens it.

The first five seconds after the emulator starts are silent, so that a Mac's
startup chime is not heard; **Suppress boot chime** in Preferences switches
that off.

Quit, and logging out, first quit each program in the environment, in front, so
that it can ask about unsaved work (SheepRazor and BasiliskII).

- Each window in the environment is a window of its own.
  With **Use host window decorations** ticked in Preferences, those with a close
  box get Gershwin's frame in place of the environment's; its buttons and edges
  act on the window in the environment, which can still ask before closing.
  Dialogs, palettes and very narrow windows keep their own look.
- With SheepRazor and BasiliskII, each program running in the environment has its
  icon in the Dock. Clicking it brings the program forward, and **Quit** on it asks the
  program to quit, and a file dropped on it opens with that program. Its windows show the same icon in Alt-Tab. Keep it in the
  Dock and clicking it later opens the program, starting Blue first if need
  be, with the backend and system it was kept from, beside any other backend.
  If another system of the same backend is
  running, Blue asks before it restarts with that one.
- Your files are in the environment, on a volume called Gershwin, and are
  opened and saved where they are. It shows the home folder and the other
  places people keep things, not the system's folders, and never devices. The
  environment's desktop is `~/Desktop`; its Trash is its own. Programs in the
  environment can change or delete anything you can in those places. To share
  one folder only: `defaults write Blue BlueSharedFolder /some/folder`. This
  is so with SheepRazor, BasiliskII, Executor2000 (which has no desktop on the
  volume) and Previous (under `/Net/nfs`, where deleting is for good); other
  backends are never given all of "/", and get `~/Shared` in its place.
- Opening a file with Blue, or dropping it on one of its windows, opens it
  there. What the environment cannot reach is copied to `~/Shared` first.
- A UTF-8 text file (.txt, .md, .csv and the like) opened with Blue is shown
  with its umlauts and line ends; what is saved there goes back to the file as
  UTF-8. A file with characters that programs there lack is offered to
  TextEdit instead. This does not happen for a file opened from the
  environment's own Open dialog.
- The clipboard is shared. With SheepRazor that includes pictures and styled
  text, both ways; a large picture pasted into a program with little memory
  arrives smaller.
- With SheepRazor, web and mail links that programs in the environment open go
  to your browser and mail program. Blue makes the environment's Finder its
  helper for `http`, `https` and `mailto` for this; its browsers still follow
  their own links.
- Sound plays through ALSA, and the environment has network access.

Opening a disk image in the file manager, dropping it on an environment window,
or **Open Disk Image...** in the Blue menu or in **Disks and CDs** puts it into
a drive and opens its window. **Eject** in the Blue menu takes it out again.
It may be a floppy, a hard disk (bare or partitioned, `.hda` of SCSI card
adapters included), a CD or DVD (`.iso`, `.toast`, `.cdr`, raw `.bin`/`.cue`),
a DiskCopy 4.2 image, or one of these packed with gzip or zip or in a `.dmg`,
which is unpacked first. What it is is told from its contents. A disk is locked
unless **Allow changes to the disk** was ticked when it was opened, which is
remembered for that file (make the file read-only to lock it again), and one
environment at a time can write to it.

**New Disk...** makes an empty, formatted disk and puts it in: an 800K or
1.4 MB floppy, or a hard disk up to 2 GB, bare for emulators or partitioned
for SCSI card adapters such as BlueSCSI. The files are plain raw images, which
other emulators read as they are. The partitioned kind has no SCSI driver (the
usual ones cannot be passed on): before a real Mac mounts it from an adapter,
a disk utility there has to install one, and it cannot be started from until a
system is installed on it.

DingusPPC has one drive, its CD-ROM, so every disk is locked there. Previous
and Executor2000 take the images in `Disks` in their folder when they start.

Printing from a program in the environment goes to the computer's default
printer. Where there is none, or with the `BluePrintToPDF` default set, it
becomes a PDF in Documents. No printer needs setting up: Blue gives the
environment one called "Gershwin Printer" by itself, over its first two starts
(a small window appears briefly each time), so printing works from the second
start on. This needs the SheepRazor backend with system 9, and Ghostscript for
the PDF.

**Library...** in Preferences (**Disks and CDs...** in Gershwin's menu) puts
disks from a third-party web archive into the environment while it runs:

- *Infinite HD*, a disk full of software, at every start once ticked.
- CDs and floppies from the archive's catalog. A disk's window opens when it
  has been mounted; **Eject** takes it out, as unticking does Infinite HD.

The library also lists collections on archive.org, chosen at its top:
shareware CDs, read in pieces like the rest, and the Garden collections. A file
there that cannot be read in pieces is downloaded whole after asking; a disk
image inside it is inserted, and anything else is left in the shared folder.
None of it has been checked, for rights or otherwise.

**Open Disk** in the Blue menu in Gershwin's bar opens the window of any disk
the environment has, as its desktop is not shown.

What has been downloaded is used without the network. The lists are kept once
fetched, until **Reload** is pressed.

Disks are not downloaded whole by themselves. What the environment reads is
fetched as it goes and kept in a sparse file in `media/cache` in the backend's
folder, to be used again the next time; Blue deletes none of it on its own.
**Downloads...** in Preferences lists
these, removes them, or downloads the rest of one. When the archive builds
Infinite HD anew, the disk starts anew with what has not changed, and the old
one, with any changes made to it, is set aside under **Downloads...**. A disk
downloaded whole stays as it is.

The environment's menus show in Gershwin's menu bar. "Show Blue Menu Bar" in
the Blue menu, or unticking **Use host menu bar** in Preferences, puts the
environment's own menu bar over the desktop instead. The "Gershwin Menu" button in that bar, or
Control-Command-M, goes back. A secondary click on that bar shows Preferences.
The choice is kept for the next start.

Hold Shift while Blue starts to get Preferences alone, for example to choose
another backend or system first. **Start Blue Environment** there starts
it.

With a UI scale factor (`GSScaleFactor`), windows, menus and the pointer are
larger by it and the guest's screen is that much smaller, at least 640x480.
By default the factor is rounded to the nearest whole number, halves going up
(1.5 gives 2), so that every guest pixel stays sharp. Preferences can turn
that off ("Scale to whole multiples"), or not scale at all ("Use Scale
Factor"). Blue reads all of this when it starts.

## Window and Full Screen views

Each window in the environment is normally a window of its own. There are two
other views of the whole environment, desktop and menu bar included: **In a
Window** and **Full Screen**. **View** in the Blue menu, or in Preferences,
switches between the three while it runs.

Full screen, a small tab hangs from the middle of the top edge. Pointing at it
opens a bar with **Exit Full Screen**, **Separate Windows** and **Minimize**;
the bar also shows for a few seconds on the way in. Control-Command-F switches
between the window and full screen. Another program picked while full screen,
with Alt-Tab for example, comes in front, and full screen returns with Blue.
Closing the window goes back to separate windows.

The view chosen is kept for the next start. Full screen needs a window manager
that lifts its frame's outline there, or the picture is cut off at the size the
window had.

## Several environments at once

With more than one backend built in, **Environments** in the Blue menu starts
another beside the one running, for example System 7.5 next to Mac OS 9, and
brings a running one forward. Each is a Blue of its own: its menus show in
Gershwin's bar while one of its windows is in front, **Quit Blue** quits only
it, and one that crashes leaves the others running. All see the same files and
share the clipboard. There is one for each backend, so two systems of the same
emulator take turns. `Blue -BlueBackend <name>` starts or brings forward one,
and with `-GSFilePath <path>` opens a file there.

## Updating the emulators

The submodules are never edited. Each backend's `build.sh` copies its
submodule, applies the patches in that backend's `patches/`, and adds Blue's own
drivers from its `Emulator/`. For SheepRazor:

    git -C Backends/SheepRazor/SheepRazor fetch
    git -C Backends/SheepRazor/SheepRazor checkout <new version>
    make

and for Basilisk II, with it in the `BACKENDS` line:

    git -C Backends/BasiliskII/macemu fetch
    git -C Backends/BasiliskII/macemu checkout <new version>
    make

and for Mini vMac, the same way in `Backends/MiniVMac/minivmac`. Mini vMac is
configured by its own tool when it is built, and Blue's glue in `Emulator/`
takes the place of its window and event code.

DingusPPC needs no patches: Blue's files replace its display, input, sound and
disk file sources, and everything else is built as it is:

    git -C Backends/DingusPPC/dingusppc fetch
    git -C Backends/DingusPPC/dingusppc checkout <new version>
    make

If a patch no longer applies, the build names it. Apply the older patches to a
scratch copy, redo that one change there, and save it again with
`git format-patch`. Keep patches small and inside `#ifdef BLUE_LIBRARY`.

## Networking

With the SheepRazor backend the environment is online from its first start,
through NAT: it gets its address by DHCP, and this computer is `10.0.2.2`.

With systems 8.5 to 9.0.4 the classic local network, which file servers and
games of that time used, is on as well. NAT does not carry its frames, so
they go beside it, each in a UDP broadcast or datagram on port 6066 of the
local network. Other computers running Blue, or Basilisk II with its
`udptunnel` option, are on the same network; a firewall has to let that port
in. No administrator rights are needed. Anyone on the local network can see
what is shared this way, so give File Sharing a password. Printers and
servers that are only on the wire are not reached: that needs raw Ethernet,
which only an administrator can grant.

## Known problems

- With the MiniVMac backend, typing much faster than a person does can lose
  keys, and Restart and Shut Down are told apart only a few seconds later.
- With the BasiliskII backend, its System 7.5 does not use the network until
  set up: in the MacTCP control panel choose Ethernet, under More give the name
  server `10.0.2.3` for the domain `.`, and restart it.
- In Preferences, choose from a pop-up menu by holding the button down and
  releasing it over the choice. A second click only closes the menu.
- A program without a file name extension cannot yet be opened from Workspace
  with a double click.

## The DingusPPC backend

It emulates the hardware of a G3 desktop computer and starts 9.2.2, 9.1 or 8.6,
as chosen in Preferences. Each of its windows is a window of its own, with its
menus in Gershwin's menu bar. Opening files other than disk images, the
clipboard, and networking are not available with it. Disk images and the library's disks
go into its one CD-ROM drive, locked. It gets a copy of the shared folder as a disk of its own,
made when it starts, and what changed there is copied back afterwards: neither
side sees the other's changes in between. A host file changed meanwhile is
kept, with the guest's beside it as "(from Mac)", and what the guest threw
away goes to `~/.Trash`. It uses a processor core all the time it is
not suspended.

## License

Blue is under the BSD 2-Clause license ([LICENSE](LICENSE)). Each emulator
keeps its own license, and so does the program it is built into.

A backend's emulator runs as a process of its own,
`<name>.backend/Resources/blue-emulator` (`executor` for Executor 2000). Blue talks to it through a socket and
shared memory and links no emulator code; only the backend's small bundle,
under Blue's license, is loaded into Blue. The emulator program is built from
the emulator, the files in the backend's `Emulator/`, `Common/BlueEmuHost.cpp`
and `Common/BlueDiskGeneric.cpp`, and is passed on under the emulator's
license. Files that say GPL-2.0-or-later are under
[LICENSE.GPL](LICENSE.GPL). Whoever passes on a built Blue has to meet the
terms of the licenses of the emulators in it.

| Backend | License of its emulator program |
| --- | --- |
| SheepRazor | GPL 2 or later. A fork of SheepShaver by Christian Bauer, Marc Hellwig and others; its copyright holders are listed in the submodule's `COPYRIGHT` |
| BasiliskII | GPL 2 or later, by Christian Bauer and others |
| Previous | that of Previous, GPL 2 or later |
| MiniVMac | GPL 2 only, by Paul C. Pratt and others, as is `Emulator/glue.c` |
| DingusPPC | GPL 3 or later, by the DingusPPC Development Team, as are Blue's files in `Backends/DingusPPC/Emulator/` |
| Executor2000 | MIT style, with cxmon under GPL 2 or later, see [its README](Backends/Executor2000/README.md) |
| MacPhoenix | GPL 2 or later, see its `LICENSING.md` |
| MacPhoenixExecutor | GPL 2 or later, as are Blue's files in `Backends/MacPhoenixExecutor/Emulator/`; Executor itself is MIT, see MacPhoenix's `LICENSING.md` |
