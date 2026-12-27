/*
 * Copyright (c) 2026 Simon Peter
 * Driver interface parts follow DingusPPC,
 * (C) 2018-26 The DingusPPC Development Team.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/*
 * Blue's removable drives.  Blue puts a disk into one by writing its file, and
 * takes it out by removing that.  Each such disk goes into the CD-ROM drive
 * of the machine, floppy and hard disk images too, so it is read-only: Mac OS
 * mounts whatever volume it finds there.  There is one drive, so a second disk
 * waits until the first is out.  The guest ejecting it removes the
 * file (imgfile_blue.cpp).
 */

#include <core/hostevents.h>
#include <core/timermanager.h>
#include <devices/common/hwcomponent.h>
#include <devices/storage/cdromdrive.h>
#include <machines/machinebase.h>

#include <string>
#include <sys/stat.h>
#include <unistd.h>

#include "blue.h"

/* The file whose disk is in the CD-ROM drive, and which file that was. */
static std::string inserted;
static ino_t insertedFile;

/* Whether the guest has locked the tray, as it does while a volume on the
   disk is mounted. */
static bool locked(const CdromDrive &drive)
{
    struct Peek : CdromDrive { using CdromDrive::drive_locked; };

    return drive.*(&Peek::drive_locked);
}

void BlueDrivesReset()
{
    inserted.clear();
}

void BlueDrivesPoll()
{
    static uint64_t looked;
    const uint64_t now = TimerManager::get_instance()->current_time_ns();
    struct stat st;

    if (blueDiskSlots.empty() || now - looked < 500000000ULL)
        return;
    looked = now;

    /* The machine's one CD-ROM drive.  Those DingusPPC can put on the SCSI
       bus end the emulator when Mac OS talks to them. */
    auto drive = dynamic_cast<CdromDrive *>(
        gMachineObj->get_comp_by_name_optional("AtapiCdrom"));
    if (!drive)
        return;

    if (!inserted.empty()) {
        if (!drive->medium_present())       /* the guest ejected it */
            inserted.clear();
        else if (!locked(*drive)
                 && (stat(inserted.c_str(), &st) != 0 || st.st_ino != insertedFile)) {
            /* A disk the guest has mounted stays until it lets go: Mac OS
               keeps the volume of one that is pulled from a locked drive, and
               takes no notice of the next disk. */
            drive->eject_image();
            inserted.clear();
        }
    }
    if (drive->medium_present())
        return;                             /* a further disk waits */

    for (const std::string &slot : blueDiskSlots) {
        if (stat(slot.c_str(), &st) != 0)
            continue;
        CdromImageEvent event;
        event.image_path = slot;
        EventManager::get_instance()->post_cdrom_event(event);
        if (event.result == CdromInsertionResult::SUCCESS) {
            inserted = slot;
            insertedFile = st.st_ino;
            return;
        }
        fprintf(stderr, "Blue: the disk in %s cannot be read\n", slot.c_str());
        unlink(slot.c_str());
    }
}
