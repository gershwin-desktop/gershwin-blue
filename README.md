# Blue

The Blue Environment for Gershwin: programs for an earlier PowerPC desktop
system beside native ones. It is an early prototype.

## Building

    git submodule update --init
    make
    make install

This needs GNUstep Make, AppKit, Xlib, ALSA (`libasound2-dev`), autoconf and
a C++ compiler. The first build also builds the emulator, from the
[SheepRazor](https://github.com/ibraud/SheepRazor) submodule, as
`libSheepRazor.so` inside `Blue.app`.

## Running

If the system ROM or disk image are missing from
`Library/Application Support/Blue`, Blue asks before downloading them from a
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

The submodule is never edited. `Emulator/build.sh` copies it, applies the
patches in `patches/`, and adds Blue's own drivers from `Emulator/`.

    git -C SheepRazor fetch
    git -C SheepRazor checkout <new version>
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

GNU General Public License, version 2 or later, as SheepRazor's.
