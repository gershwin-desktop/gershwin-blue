include $(GNUSTEP_MAKEFILES)/common.make

BUNDLE_NAME = BasiliskII
BUNDLE_EXTENSION = .backend
BasiliskII_OBJC_FILES = BasiliskIIBackend.m
BasiliskII_PRINCIPAL_CLASS = BasiliskIIBackend
ADDITIONAL_OBJCFLAGS += -fobjc-arc -Wall -I../../Common
BasiliskII_BUNDLE_LIBS = -Lobj-emulator -lBasiliskII
ADDITIONAL_LDFLAGS += -Wl,-rpath,'$$ORIGIN/Resources'

include $(GNUSTEP_MAKEFILES)/bundle.make

# The emulator is a library of its own, built from the submodule here.
before-all::
	./build.sh

after-all::
	$(MKDIRS) BasiliskII.backend/Resources
	cp obj-emulator/libBasiliskII.so BasiliskII.backend/Resources/

after-clean::
	rm -rf obj-emulator
