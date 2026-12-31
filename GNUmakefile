# Builds all of Blue: the application, each backend asked for below, and that
# backend's emulator with its submodule and patches.

# Which backends to build into Blue, each a directory in Backends/.
BACKENDS ?= SheepRazor MacPhoenixExecutor

# sudo drops GNUSTEP_MAKEFILES.
ifeq ($(GNUSTEP_MAKEFILES),)
GNUSTEP_MAKEFILES := $(shell gnustep-config --variable=GNUSTEP_MAKEFILES 2>/dev/null)
endif
ifeq ($(GNUSTEP_MAKEFILES),)
GNUSTEP_MAKEFILES := /System/Library/Makefiles
endif
export GNUSTEP_MAKEFILES
GNUSTEP_INSTALLATION_DOMAIN = SYSTEM

include $(GNUSTEP_MAKEFILES)/common.make

APP_NAME = Blue
Blue_OBJC_FILES = main.m BlueBackends.m BlueGuest.m BlueGuestMenus.m \
	BlueNativeMenuBar.m BlueOverlayMenuBar.m BluePreferences.m \
	BlueDownload.m BlueScreenView.m BlueStartup.m BlueWindows.m \
	BluePointer.m BlueScroll.m BlueKeyboard.m BlueTyping.m BlueClipboard.m BlueFiles.m BlueStandIns.m BlueEnvironment.m BlueIdentity.m \
	BlueMedia.m BlueLibrary.m
# Setting up, pausing when idle, and what follows when the guest fails.
Blue_OBJC_FILES += BlueSetup.m BlueIdle.m BlueRecovery.m
Blue_LANGUAGES = English
Blue_LOCALIZED_RESOURCE_FILES = Localizable.strings
Blue_OBJC_FILES += BlueLinks.m
# The disks kept on this computer, and the reader that completes them.
Blue_OBJC_FILES += BlueStorage.m
# Host text, as the guest reads it.
Blue_OBJC_FILES += BlueText.m
Blue_CC_FILES += Common/BlueDisk.cpp
# The library's collections on archive.org.
Blue_OBJC_FILES += BlueCollections.m
# Disk images opened from this computer, and the printer.
Blue_OBJC_FILES += BlueDiskImages.m BluePrint.m
# One Blue for each environment that runs.
Blue_OBJC_FILES += BlueInstances.m
# What an image is, unpacking it, and new disks.
Blue_CC_FILES += Common/BlueDiskFormat.cpp Common/BlueNewDisk.cpp
Blue_GUI_LIBS = -lX11 -lXext -lcurl -lz
# The guest's screen as a whole, in a window or full screen.
Blue_OBJC_FILES += BlueViews.m
# Logs, a guest that hangs, and quitting its programs first.
Blue_OBJC_FILES += BlueLog.m BlueWatchdog.m BlueQuit.m
Blue_RESOURCE_FILES = Icons/BlueArchive.png Icons/BlueEncoded.png \
	Icons/BlueDiskImage.png
ADDITIONAL_OBJCFLAGS += -fobjc-arc -Wall -ICommon

include $(GNUSTEP_MAKEFILES)/application.make

# Only the backends asked for are left inside Blue.app.
# What stands in the Dock for each program running in the guest.
after-all::
	$(MAKE) -C StandIn
	cp StandIn/obj/BlueStandIn Blue.app/Resources/

after-all::
	rm -rf Blue.app/Resources/Backends
	$(MKDIRS) Blue.app/Resources/Backends
	for b in $(BACKENDS); do \
	  $(MAKE) -C Backends/$$b && \
	  cp -a Backends/$$b/$$b.backend Blue.app/Resources/Backends/ || exit 1; \
	done

after-clean::
	$(MAKE) -C StandIn clean
	for b in Backends/*/; do $(MAKE) -C $$b clean || exit 1; done
