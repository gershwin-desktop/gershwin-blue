include $(GNUSTEP_MAKEFILES)/common.make

# Which backends to build into Blue, each a directory in Backends/.
BACKENDS ?= SheepRazor

APP_NAME = Blue
Blue_OBJC_FILES = main.m BlueBackends.m BlueGuest.m BlueGuestMenus.m \
	BlueNativeMenuBar.m BlueOverlayMenuBar.m BluePreferences.m \
	BlueDownload.m BlueScreenView.m BlueStartup.m BlueWindows.m \
	BlueKeyboard.m BlueClipboard.m BlueFiles.m
Blue_GUI_LIBS = -lX11
Blue_RESOURCE_FILES = Icons/BlueArchive.png Icons/BlueEncoded.png
ADDITIONAL_OBJCFLAGS += -fobjc-arc -Wall -ICommon

include $(GNUSTEP_MAKEFILES)/application.make

# Only the backends asked for are left inside Blue.app.
after-all::
	rm -rf Blue.app/Resources/Backends
	$(MKDIRS) Blue.app/Resources/Backends
	for b in $(BACKENDS); do \
	  $(MAKE) -C Backends/$$b && \
	  cp -a Backends/$$b/$$b.backend Blue.app/Resources/Backends/ || exit 1; \
	done

after-clean::
	for b in Backends/*/; do $(MAKE) -C $$b clean || exit 1; done
