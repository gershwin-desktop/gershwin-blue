# libmacphoenix.so: MacPhoenix's ROM machine (the UAE 68k core and the Mac
# around it) with Blue's glue, built from the copy of the submodule that
# build.sh makes.
cmake_minimum_required(VERSION 3.16)
project(blue-macphoenix LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_C_STANDARD 11)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(PROJECT_SOURCE_DIR ${MACPHOENIX})
# No Qt: see shim/.
set(Qt6_DIR ${CMAKE_CURRENT_SOURCE_DIR}/shim)

function(phoenix_exempt_from_hardening)
endfunction()

find_package(Threads REQUIRED)
find_package(Qt6 6.4 COMPONENTS Core REQUIRED)

add_subdirectory(${MACPHOENIX}/src/cpu src/cpu EXCLUDE_FROM_ALL)

set(src ${MACPHOENIX}/src)
set(core
  adb audio cdrom cpu_context disk boot_progress guest_ui text_feed
  command_bridge snapshot mac_roman network_info emul_op emulator_init ether
  extfs macos_util main rom_patches rsrc_patches scsi serial slot_rom sony
  timer timer_unix user_strings video xpram)
list(TRANSFORM core PREPEND ${src}/core/)
list(TRANSFORM core APPEND .cpp)

add_library(mac_core STATIC ${core}
  ${src}/common/platform.cpp ${src}/common/sigsegv.cpp
  ${src}/drivers/platform/platform_unix.cpp
  ${src}/drivers/platform/timer_interrupt.cpp
  ${src}/drivers/platform/platform_adapter.cpp
  ${src}/drivers/platform/platform_null.cpp
  ${src}/drivers/audio/audio_null.cpp ${src}/drivers/video/video_null.cpp
  ${src}/cpu/kpx/kpx_stub.cpp
  ${src}/drivers/scsi/scsi_adapter.cpp ${src}/drivers/scsi/scsi_null.cpp
  ${src}/drivers/serial/serial_adapter.cpp
  ${src}/drivers/ether/ether_adapter.cpp ${src}/drivers/ether/ether_null.cpp
  ${src}/drivers/disk/disk_null.cpp ${src}/drivers/null_drivers.cpp
  ${src}/config/machine_profile.cpp)
# The stand-ins for what Blue's drivers or emulator.cpp define give way.
set_source_files_properties(${src}/drivers/null_drivers.cpp PROPERTIES
  COMPILE_DEFINITIONS "ClipInit=NullClipInit;ClipExit=NullClipExit;GetScrap=NullGetScrap;ZeroScrap=NullZeroScrap;PutScrap=NullPutScrap;LoadXPRAM=NullLoadXPRAM;SaveXPRAM=NullSaveXPRAM")
set_source_files_properties(${src}/drivers/platform/platform_null.cpp PROPERTIES
  COMPILE_DEFINITIONS "VideoInterrupt=NullVideoInterrupt;VideoQuitFullScreen=NullVideoQuitFullScreen")
target_include_directories(mac_core PUBLIC
  ${src}/core ${src}/common/include ${src}/config ${src}/cpu
  ${src}/cpu/uae_cpu ${src}/cpu/core ${src}/drivers ${src}/drivers/platform ${src}/drivers/video
  ${src}/drivers/audio ${src}/drivers/ether
  ${src}/ipc)
target_compile_definitions(mac_core PRIVATE HAVE_SIGINFO_T HAVE_SIGACTION
  HAVE_SIGSEGV_SKIP_INSTRUCTION HAVE_UNISTD_H)
target_compile_options(mac_core PRIVATE -Wno-sign-compare)
target_link_libraries(mac_core PUBLIC Qt6::Core Threads::Threads)

# Blue's drivers for Basilisk II, on MacPhoenix's core.
set(blue ${BLUE_BASILISK})
add_library(macphoenix SHARED
  Emulator/emulator.cpp Emulator/absent.cpp
  ${blue}/video_blue.cpp ${blue}/windows_blue.cpp ${blue}/guest_blue.cpp
  ${blue}/pause_blue.cpp ${blue}/clip_blue.cpp ${blue}/audio_blue.cpp
  ${BLUE_COMMON}/BlueGuestApps.cpp ${BLUE_COMMON}/BlueEmuAPI.cpp)
target_include_directories(macphoenix PRIVATE
  $<TARGET_PROPERTY:mac_core,INTERFACE_INCLUDE_DIRECTORIES>
  ${CMAKE_CURRENT_SOURCE_DIR}/shim/include
  ${CMAKE_CURRENT_SOURCE_DIR}/Emulator ${blue} ${BLUE_COMMON})
target_compile_definitions(macphoenix PRIVATE BLUE_LIBRARY BLUE_BASILISK BLUE_MACPHOENIX
  HAVE_SIGSEGV_SKIP_INSTRUCTION HAVE_SIGINFO_T HAVE_SIGACTION HAVE_UNISTD_H)
target_link_libraries(macphoenix PRIVATE asound X11)
target_link_libraries(macphoenix PRIVATE
  -Wl,--start-group -Wl,--whole-archive mac_core cpu -Wl,--no-whole-archive cpu_core cpu_core_uae uae_cpu uae_jit
  vm_alloc cpuemu_ff cpustbl_ff -Wl,--end-group Threads::Threads)
target_link_options(macphoenix PRIVATE -Wl,--no-undefined)
