include $(GNUSTEP_MAKEFILES)/common.make

BUNDLE_NAME = MacPhoenix
BUNDLE_EXTENSION = .backend
MacPhoenix_OBJC_FILES = MacPhoenixBackend.m
MacPhoenix_PRINCIPAL_CLASS = MacPhoenixBackend
ADDITIONAL_OBJCFLAGS += -fobjc-arc -Wall -I../../Common
EMULATOR_LIB = macphoenix
include ../../Common/emulator.make

include $(GNUSTEP_MAKEFILES)/bundle.make

# The emulator is a library of its own, built from the submodule here, and runs
# as a process of its own (Common/emulator.make).
before-all::
	./build.sh

after-clean::
	rm -rf obj-emulator
