# Builds libDingusPPC.so.  SRC is the submodule and OUT where the objects go.
# Every source file of DingusPPC is taken except the ones for SDL and cubeb,
# whose work is done by the *_blue.cpp files here, so files that a newer
# version adds are picked up.
skip := %/main.cpp %/main_sdl.cpp %_sdl.cpp %/soundserver_cubeb.cpp
dirs := core cpu/ppc debugger devices devices/common devices/common/* \
        devices/ethernet devices/floppy devices/ioctrl devices/memctrl \
        devices/serial devices/sound devices/storage devices/video machines utils
sources := $(filter-out $(skip),$(foreach d,$(dirs),$(wildcard $(SRC)/$(d)/*.cpp))) \
        $(SRC)/thirdparty/loguru/loguru.cpp
objects := $(patsubst $(SRC)/%.cpp,$(OUT)/%.o,$(sources)) \
        $(patsubst %.cpp,$(OUT)/blue/%.o,$(notdir $(wildcard $(HERE)/*.cpp) $(COMMON)/BlueEmuAPI.cpp \
                $(COMMON)/BlueDisk.cpp))

flags := -std=c++20 -g -O3 -fPIC -fno-strict-aliasing \
        -DSUPPORTS_PPC_LITTLE_ENDIAN_MODE=0 -DSUPPORTS_MEMORY_CTRL_ENDIAN_MODE=0 \
        -I$(SRC) -I$(SRC)/devices -I$(SRC)/cpu/ppc -I$(SRC)/debugger -I$(SRC)/utils \
        -I$(SRC)/thirdparty/loguru -I$(SRC)/thirdparty/CLI11 -I$(HERE) -I$(COMMON) \
        -MMD -MP

vpath %.cpp $(HERE) $(COMMON)

$(OUT)/libDingusPPC.so: $(objects)
	$(CXX) -shared -Wl,-Bsymbolic -Wl,-z,defs -o $@ $(objects) -lasound -lcurl -lpthread -ldl

$(OUT)/blue/%.o: %.cpp
	@mkdir -p $(dir $@)
	$(CXX) $(flags) -Wall -c $< -o $@

$(OUT)/%.o: $(SRC)/%.cpp
	@mkdir -p $(dir $@)
	$(CXX) $(flags) -c $< -o $@

-include $(objects:.o=.d)
