include $(GNUSTEP_MAKEFILES)/common.make

APP_NAME = Blue
Blue_OBJC_FILES = main.m BlueGuest.m BlueGuestMenus.m BlueNativeMenuBar.m \
	BlueOverlayMenuBar.m BluePreferences.m BlueDownload.m BlueEmulator.m BlueScreenView.m BlueStartup.m \
	BlueWindows.m BlueKeyboard.m BlueClipboard.m BlueFiles.m
Blue_GUI_LIBS = -Lobj-emulator -lSheepRazor -lX11
Blue_RESOURCE_FILES = Icons/BlueArchive.png Icons/BlueEncoded.png
ADDITIONAL_LDFLAGS += -Wl,-rpath,'$$ORIGIN/Resources'
ADDITIONAL_OBJCFLAGS += -fobjc-arc -Wall

include $(GNUSTEP_MAKEFILES)/application.make

# The emulator is a library of its own, built from the SheepRazor submodule.
before-all::
	./Emulator/build.sh

after-all::
	$(MKDIRS) Blue.app/Resources
	cp obj-emulator/libSheepRazor.so Blue.app/Resources/
