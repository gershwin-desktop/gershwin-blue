include $(GNUSTEP_MAKEFILES)/common.make

BUNDLE_NAME = Executor2000
BUNDLE_EXTENSION = .backend
Executor2000_OBJC_FILES = Executor2000Backend.m
Executor2000_CC_FILES = Emulator/client.cpp
Executor2000_PRINCIPAL_CLASS = Executor2000Backend
ADDITIONAL_OBJCFLAGS += -fobjc-arc -Wall -I../../Common -IEmulator
ADDITIONAL_CCFLAGS += -std=c++17 -Wall -I../../Common -IEmulator

include $(GNUSTEP_MAKEFILES)/bundle.make

# The emulator is a program of its own, built from the submodule here.
before-all::
	./build.sh

after-all::
	$(MKDIRS) Executor2000.backend/Resources
	cp obj-emulator/executor Executor2000.backend/Resources/

after-clean::
	rm -rf obj-emulator
