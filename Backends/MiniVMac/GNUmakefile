include $(GNUSTEP_MAKEFILES)/common.make

BUNDLE_NAME = MiniVMac
BUNDLE_EXTENSION = .backend
MiniVMac_OBJC_FILES = MiniVMacBackend.m
MiniVMac_PRINCIPAL_CLASS = MiniVMacBackend
vpath BlueSharedVolume.cpp ../../Common
MiniVMac_CC_FILES += BlueSharedVolume.cpp
ADDITIONAL_OBJCFLAGS += -fobjc-arc -Wall -I../../Common
EMULATOR_LIB = MiniVMac
include ../../Common/emulator.make

include $(GNUSTEP_MAKEFILES)/bundle.make

# The emulator is a library of its own, built from the submodule here, and runs
# as a process of its own (Common/emulator.make).
before-all::
	./build.sh

after-clean::
	rm -rf obj-emulator
