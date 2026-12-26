include $(GNUSTEP_MAKEFILES)/common.make

BUNDLE_NAME = DingusPPC
BUNDLE_EXTENSION = .backend
DingusPPC_OBJC_FILES = DingusPPCBackend.m
DingusPPC_PRINCIPAL_CLASS = DingusPPCBackend
ADDITIONAL_OBJCFLAGS += -fobjc-arc -Wall -I../../Common
DingusPPC_BUNDLE_LIBS = -Lobj-emulator -lDingusPPC
ADDITIONAL_LDFLAGS += -Wl,-rpath,'$$ORIGIN/Resources'

include $(GNUSTEP_MAKEFILES)/bundle.make

# The emulator is a library of its own, built from the submodule here.
before-all::
	./build.sh

after-all::
	$(MKDIRS) DingusPPC.backend/Resources
	cp obj-emulator/libDingusPPC.so DingusPPC.backend/Resources/

after-clean::
	rm -rf obj-emulator
