# Blue

The Blue Environment for Gershwin: programs for an earlier PowerPC desktop
system beside native ones. It is an early prototype.

## Building

    make
    make install

This needs GNUstep Make, AppKit and Xlib.

## Running

Blue starts [SheepRazor](https://github.com/ibraud/SheepRazor), which it
expects on PATH (or in the `BlueEmulator` default). If the system ROM or disk
image are missing from `Library/Application Support/Blue`, Blue asks before
downloading them from a third-party web archive. Neither is part of this
repository. Files in `~/Blue Environment Shared` appear in the Blue
Environment.

Preferences chooses where the environment's menus show: in its own menu bar,
laid over the desktop (the default), or in Gershwin's. With its own menu bar,
a secondary click on that bar shows Preferences.

## Not done yet

- A window of its own for each program (for now there is one "Blue
  Environment" window)
- Opening a program from Workspace
- The keyboard
- Submenus in Gershwin's menu bar
- Hiding the overlaid menu bar while no program in the environment is active
