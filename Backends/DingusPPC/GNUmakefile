include $(GNUSTEP_MAKEFILES)/common.make

BUNDLE_NAME = DingusPPC
BUNDLE_EXTENSION = .backend
DingusPPC_OBJC_FILES = DingusPPCBackend.m
DingusPPC_PRINCIPAL_CLASS = DingusPPCBackend
ADDITIONAL_OBJCFLAGS += -fobjc-arc -Wall -I../../Common
EMULATOR_LIB = DingusPPC
include ../../Common/emulator.make
# The shared folder as a disk, which the emulator cannot show itself.
vpath BlueSharedVolume.cpp ../../Common
DingusPPC_CC_FILES += BlueSharedVolume.cpp

include $(GNUSTEP_MAKEFILES)/bundle.make

# The emulator is a library of its own, built from the submodule here, and runs
# as a process of its own (Common/emulator.make).
before-all::
	./build.sh

after-clean::
	rm -rf obj-emulator
