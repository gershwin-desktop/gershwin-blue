include $(GNUSTEP_MAKEFILES)/common.make

BUNDLE_NAME = Previous
BUNDLE_EXTENSION = .backend
Previous_OBJC_FILES = PreviousBackend.m
Previous_PRINCIPAL_CLASS = PreviousBackend
ADDITIONAL_OBJCFLAGS += -fobjc-arc -Wall -I../../Common
EMULATOR_LIB = previous
include ../../Common/emulator.make

include $(GNUSTEP_MAKEFILES)/bundle.make

# The emulator is a library of its own, built from the sources fetched here.
before-all::
	./build.sh

after-clean::
	rm -rf obj-emulator
