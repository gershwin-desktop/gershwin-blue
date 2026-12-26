include $(GNUSTEP_MAKEFILES)/common.make

BUNDLE_NAME = BasiliskII
BUNDLE_EXTENSION = .backend
BasiliskII_OBJC_FILES = BasiliskIIBackend.m
BasiliskII_PRINCIPAL_CLASS = BasiliskIIBackend
ADDITIONAL_OBJCFLAGS += -fobjc-arc -Wall -I../../Common
EMULATOR_LIB = BasiliskII
include ../../Common/emulator.make

include $(GNUSTEP_MAKEFILES)/bundle.make

# The emulator is a library of its own, built from the submodule here, and runs
# as a process of its own (Common/emulator.make).
before-all::
	./build.sh

after-clean::
	rm -rf obj-emulator
