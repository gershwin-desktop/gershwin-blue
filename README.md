# Blue

The Blue Environment for Gershwin: programs for an earlier PowerPC desktop
system beside native ones. It is an early prototype.

## Building

    make
    sudo make install

The one `GNUmakefile` at the top builds everything, fetching each backend's
submodule the first time.

This needs GNUstep Make, AppKit, Xlib, ALSA (`libasound2-dev`), autoconf and
a C++ compiler.

## Backends

What runs the environment is a backend: a bundle of its own inside
`Blue.app/Resources/Backends`. Which ones are built is set by the `BACKENDS`
line in `GNUmakefile`, and only SheepRazor is by default. Each name is a
directory in `Backends/`, with a `GNUmakefile` that builds `<name>.backend`.

| Backend | Guests | Emulator |
| --- | --- | --- |
| SheepRazor | PowerPC | [SheepRazor](https://github.com/ibraud/SheepRazor) |

With more than one built in, Preferences chooses between them, and the choice
is used from the next start. One backend runs at a time, and each keeps its
files in a folder of its own.

A backend is a bundle whose principal class adopts `BlueBackend`
(`Common/BlueBackend.h`) and which reaches its emulator through the calls in
`Common/BlueEmu.h`. Blue knows nothing else about it.

## Running

If the system ROM or disk image are missing from
`Library/Application Support/Blue/<backend>`, Blue asks before downloading them from a
third-party web archive. Neither is part of this repository.

- Each window in the environment is a window of its own.
- Files in `~/Blue Environment Shared` appear in the environment. Opening a
  file with Blue, or dropping it on one of its windows, opens it there.
- The text clipboard is shared, sound plays through ALSA, and the environment
  has network access.

Preferences chooses where the environment's menus show: in its own menu bar,
laid over the desktop (the default), or in Gershwin's. With its own menu bar,
a secondary click on that bar shows Preferences. Preferences can also suspend
the environment.

## Updating SheepRazor

The submodule is never edited. `Backends/SheepRazor/build.sh` copies it,
applies the patches in `Backends/SheepRazor/patches/`, and adds Blue's own
drivers from `Backends/SheepRazor/Emulator/`.

    git -C Backends/SheepRazor/SheepRazor fetch
    git -C Backends/SheepRazor/SheepRazor checkout <new version>
    make

If a patch no longer applies, the build names it. Apply the older patches to a
scratch copy, redo that one change there, and save it again with
`git format-patch`. Keep patches small and inside `#ifdef BLUE_LIBRARY`.

## Known problems

- With its own menu bar, the buttons in Preferences can fail to react while a
  window of the environment is behind them.
- Quitting does not shut the environment down cleanly while one of its
  programs shows a dialog, and the next start then checks the disk.
- A program without a file name extension cannot yet be opened from Workspace
  with a double click.

## License

GNU General Public License, version 2 or later, as SheepRazor's. See
[LICENSE](LICENSE).

The SheepRazor backend builds SheepRazor into Blue. SheepRazor is a fork of
SheepShaver by Christian Bauer, Marc Hellwig and others. Its copyright holders
are listed in the `COPYRIGHT` file of the submodule, and each source file keeps
its own notice.
