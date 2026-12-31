include $(GNUSTEP_MAKEFILES)/common.make

BUNDLE_NAME = MacPhoenixExecutor
BUNDLE_EXTENSION = .backend
MacPhoenixExecutor_OBJC_FILES = MacPhoenixExecutorBackend.m
MacPhoenixExecutor_PRINCIPAL_CLASS = MacPhoenixExecutorBackend
ADDITIONAL_OBJCFLAGS += -fobjc-arc -Wall -I../../Common

EMULATOR_LIB = macphoenixexecutor
include ../../Common/emulator.make

include $(GNUSTEP_MAKEFILES)/bundle.make

# The emulator is a library built from mac-phoenix, linked into a program of
# its own by emulator.make.
before-all::
	./build.sh

after-clean::
	rm -rf obj-emulator/build obj-emulator/tree obj-emulator/*.so obj-emulator/stamp
