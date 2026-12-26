include $(GNUSTEP_MAKEFILES)/common.make

BUNDLE_NAME = MiniVMac
BUNDLE_EXTENSION = .backend
MiniVMac_OBJC_FILES = MiniVMacBackend.m
MiniVMac_PRINCIPAL_CLASS = MiniVMacBackend
ADDITIONAL_OBJCFLAGS += -fobjc-arc -Wall -I../../Common
MiniVMac_BUNDLE_LIBS = -Lobj-emulator -lMiniVMac
ADDITIONAL_LDFLAGS += -Wl,-rpath,'$$ORIGIN/Resources'

include $(GNUSTEP_MAKEFILES)/bundle.make

# The emulator is a library of its own, built from the submodule here.
before-all::
	./build.sh

after-all::
	$(MKDIRS) MiniVMac.backend/Resources
	cp obj-emulator/libMiniVMac.so MiniVMac.backend/Resources/

after-clean::
	rm -rf obj-emulator
