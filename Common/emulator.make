# For a backend's GNUmakefile, after BUNDLE_NAME and before bundle.make, with
# EMULATOR_LIB naming the emulator's library in obj-emulator (without "lib"
# and ".so").  The bundle gets Blue's side of the calls, and in its Resources
# the emulator as a process of its own.
vpath BlueEmuClient.cpp ../../Common
$(BUNDLE_NAME)_CC_FILES += BlueEmuClient.cpp
ADDITIONAL_CCFLAGS += -std=c++17 -Wall -I../../Common

# The rule below must not become what a plain "make" makes.
.DEFAULT_GOAL := all

after-all::
	$(MKDIRS) $(BUNDLE_NAME).backend/Resources
	cp obj-emulator/lib$(EMULATOR_LIB).so $(BUNDLE_NAME).backend/Resources/
	$(CXX) -std=c++17 -O2 -Wall -I../../Common ../../Common/BlueEmuHost.cpp \
	  -o $(BUNDLE_NAME).backend/Resources/blue-emulator \
	  -Lobj-emulator -l$(EMULATOR_LIB) -lpthread -ldl \
	  -Wl,--export-dynamic-symbol=snd_pcm_writei \
	  -Wl,--export-dynamic-symbol=recv,--export-dynamic-symbol=send -Wl,-rpath,'$$ORIGIN'
