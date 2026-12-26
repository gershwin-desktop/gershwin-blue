include $(GNUSTEP_MAKEFILES)/common.make

BUNDLE_NAME = SheepRazor
BUNDLE_EXTENSION = .backend
SheepRazor_OBJC_FILES = SheepRazorBackend.m
SheepRazor_PRINCIPAL_CLASS = SheepRazorBackend
ADDITIONAL_OBJCFLAGS += -fobjc-arc -Wall -I../../Common
SheepRazor_BUNDLE_LIBS = -Lobj-emulator -lSheepRazor
ADDITIONAL_LDFLAGS += -Wl,-rpath,'$$ORIGIN/Resources'

include $(GNUSTEP_MAKEFILES)/bundle.make

# The emulator is a library of its own, built from the submodule here.
before-all::
	./build.sh

after-all::
	$(MKDIRS) SheepRazor.backend/Resources
	cp obj-emulator/libSheepRazor.so SheepRazor.backend/Resources/

after-clean::
	rm -rf obj-emulator
