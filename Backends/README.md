# Adding a backend

A backend is a directory `Backends/<name>/` whose `GNUmakefile` builds
`<name>.backend`. The top `GNUmakefile` builds the ones on its `BACKENDS`
line and copies them into `Blue.app`; SheepRazor and MacPhoenixExecutor are on it by default.
Keep everything about one emulator in its directory, so that the others are
untouched by it.

`Backends/SheepRazor/` is the model: `GNUmakefile`, `build.sh` (fetches the
submodule when it is missing and builds the emulator as a library), the
emulator as a submodule, and `patches/` applied to a copy of it, so that the
submodule stays easy to update.

A `build.sh` says what it is doing: it sources `Common/build-steps.sh`, names
each step with `say` and runs long commands with `run`, which shows their output
and keeps it in `obj-emulator/build.log`.

## The emulator's process

The emulator is a library that provides the calls of `Common/BlueEmu.h`, and it
runs in a process of its own, never inside Blue: a crash does not take Blue
with it, and Blue's license is not the emulator's. `Common/emulator.make` does
this. In the backend's `GNUmakefile`, before `bundle.make`:

    EMULATOR_LIB = <library name, without "lib" and ".so">
    include ../../Common/emulator.make

and no `_BUNDLE_LIBS`, rpath or copying of the library of its own. The bundle
then holds `Common/BlueEmuClient.cpp`, whose `BlueEmuGetAPI()` starts
`Resources/blue-emulator` (`Common/BlueEmuHost.cpp` linked with the library),
so the principal class needs no change. What this asks of the emulator:

- Nothing but `BlueEmu.h` is called from the bundle. Settings go to it in files
  in the folder given to `Start`, or in the environment.
- `Running` is true as soon as `Start` has returned true. Once it is false the
  process ends at once, so the guest's disks are written by then.
- `Lock`, `Screen`, `Windows`, `WindowPixels` and `Serial` work from a thread
  other than the one that calls the rest.
- Blue reads the guest's memory with `Peek`, many small pieces at a time. When
  memory lies in one piece in the emulator, export `BlueEmuMemory` too, and
  Blue reads it directly; otherwise each read is a message there and back.
  Reading directly uses `process_vm_readv`, which only Linux has; elsewhere
  every read is a message.
- Optional: `BlueEmuApps`, `BlueEmuFrontApp` and `BlueEmuQuitApp` give Blue the
  guest's running programs, which it then shows in the Dock. SheepRazor and
  BasiliskII have them, from `Common/BlueGuestApps.cpp`.

On Quit the emulator process is muted, so that the guest is not heard beeping
as it shuts down. This works for sound written with ALSA's `snd_pcm_writei`;
an emulator that plays another way is not muted.

Check with `nm -DC <name>.backend/<name>` that no emulator code is in the
bundle. Files that run in Blue (the principal class and what is linked with
it) are BSD-2-Clause and hold no emulator code; files built into the emulator
program may follow the emulator's license.

Executor2000 has a process and a protocol of its own.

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

## Shared files

`shared` is the folder `-startInFolder:...` is given.  An emulator of the
Basilisk II family shows it with `Common/BlueExtfs.cpp` in place of its
`extfs_unix.cpp`.  `Common/BlueMacName.h` says what a host file is called in
the guest, and `Common/BlueReach.h` what may be touched; use both, and only
then answer `YES` to `-sharesRoot` to be given all of "/".  Without it the
backend is given `~/Shared`.

An emulator that cannot show a folder can give its guest a copy as a disk:
`Common/BlueSharedVolume.h` makes an HFS volume of `shared` and brings the
changes back once the guest has let go of it, as DingusPPC does.  It is a
snapshot, so such a backend does not answer `-sharesRoot`.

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
