include $(GNUSTEP_MAKEFILES)/common.make

BUNDLE_NAME = SheepRazor
BUNDLE_EXTENSION = .backend
SheepRazor_OBJC_FILES = SheepRazorBackend.m
SheepRazor_PRINCIPAL_CLASS = SheepRazorBackend
ADDITIONAL_OBJCFLAGS += -fobjc-arc -Wall -I../../Common
EMULATOR_LIB = SheepRazor
include ../../Common/emulator.make

include $(GNUSTEP_MAKEFILES)/bundle.make

# The emulator is a library of its own, built from the submodule here, and runs
# as a process of its own (Common/emulator.make).
before-all::
	./build.sh

after-clean::
	rm -rf obj-emulator
