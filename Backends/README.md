# Adding a backend

A backend is a directory `Backends/<name>/` whose `GNUmakefile` builds
`<name>.backend`. The top `GNUmakefile` builds the ones on its `BACKENDS`
line and copies them into `Blue.app`; only SheepRazor is on it by default.
Keep everything about one emulator in its directory, so that the others are
untouched by it.

`Backends/SheepRazor/` is the model: `GNUmakefile`, `build.sh` (fetches the
submodule when it is missing and builds the emulator as a library), the
emulator as a submodule, and `patches/` applied to a copy of it, so that the
submodule stays easy to update. An emulator that cannot be linked into Blue,
for its language or its license, needs more thought first.

## The two interfaces

- `Common/BlueBackend.h`: the principal class of the bundle. It says what to
  download (with SHA-256), starts the emulator, tells when the guest has
  started and shuts it down.
- `Common/BlueEmu.h`: the table of calls into the running emulator. Every
  entry must be set; one that does not apply does nothing and returns 0.

## Guests shown as one screen

Blue's windows and menus come from the memory of the classic guests. For any
other system, answer `YES` to `-showsWholeScreen`: the guest is then shown in
one window, with its own menus. Such a backend needs only `Start`, `Running`,
`Screen`, `MouseMove`, `MouseButton`, `Key` and `SetPaused` to do something.
`Screen` returns the latest frame between `Lock` and `Unlock`, and
`-booted` can answer `YES` as soon as there is one.

## Disks and CDs

`-startInFolder:shared:drives:screen:` is given the paths of removable drives.
A file at such a path means a disk is in that drive; deleting it ejects it,
and the guest ejecting it deletes it. The file describes the disk, and
`Common/BlueDisk.h` is a C API that reads and writes it, fetching pieces as
they are needed. Hook it into the emulator's disk layer: for the two forks of
the Basilisk II disk code this is `Common/BlueDiskGeneric.cpp` and a small
patch. Link `-lcurl`.

Answer `YES` to `-hasDrives` once that works; without it Blue does not offer
the library. The catalog lists only disks for the classic guests. A backend
whose systems are too old for Infinite HD names another in `-infiniteHD`.

## System versions

A backend that can start several systems implements `-systems` (their names,
the default first) and `-useSystem:`, which is called before anything else.
`-downloads` then lists that system's files. Preferences offers the choice,
and it is used from the next start.
