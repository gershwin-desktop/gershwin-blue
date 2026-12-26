include $(GNUSTEP_MAKEFILES)/common.make

BUNDLE_NAME = Previous
BUNDLE_EXTENSION = .backend
Previous_OBJC_FILES = PreviousBackend.m
Previous_PRINCIPAL_CLASS = PreviousBackend
ADDITIONAL_OBJCFLAGS += -fobjc-arc -Wall -I../../Common
Previous_BUNDLE_LIBS = -Lobj-emulator -lprevious
ADDITIONAL_LDFLAGS += -Wl,-rpath,'$$ORIGIN/Resources'

include $(GNUSTEP_MAKEFILES)/bundle.make

# The emulator is a library of its own, built from the sources fetched here.
before-all::
	./build.sh

after-all::
	$(MKDIRS) Previous.backend/Resources
	cp obj-emulator/libprevious.so Previous.backend/Resources/

after-clean::
	rm -rf obj-emulator
