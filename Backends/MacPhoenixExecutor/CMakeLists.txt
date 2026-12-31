# Builds libmacphoenixexecutor.so: MacPhoenix's Executor with Blue's calls,
# from a patched copy of mac-phoenix (MACPHOENIX).  Nothing of mac-phoenix's
# server or desktop application is built, so nothing needs Qt.
cmake_minimum_required(VERSION 3.20)
project(blue-macphoenix-executor C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(PROJECT_SOURCE_DIR ${MACPHOENIX})

set(BUILD_EXECUTOR ON)
set(BUILD_TESTS OFF)
set(EXECUTOR_DESKTOP OFF)
set(EXECUTOR_NET posix CACHE STRING "")
function(phoenix_exempt_from_hardening target)
endfunction()
add_compile_options(-fexceptions)
find_package(Threads REQUIRED)
find_package(ALSA REQUIRED)

add_subdirectory(${MACPHOENIX}/src/cpu/mame mame)
add_subdirectory(${MACPHOENIX}/src/cpu/core cpucore)
add_subdirectory(${MACPHOENIX}/executor executor)

add_library(macphoenixexecutor SHARED
    Emulator/emulator.cpp
    Emulator/windows.cpp
    Emulator/sound.cpp
    ${BLUE_COMMON}/BlueEmuAPI.cpp)
target_include_directories(macphoenixexecutor PRIVATE ${BLUE_COMMON}
    ${MACPHOENIX}/executor/frontends/phoenix ${MACPHOENIX}/executor/frontends/headless
    ${ALSA_INCLUDE_DIRS})
target_compile_options(macphoenixexecutor PRIVATE -fno-delete-null-pointer-checks)
# executor_platform_glue: the g_platform the CPU cores expect.
target_link_libraries(macphoenixexecutor PRIVATE front-end-phoenix
    executor_platform_glue ${ALSA_LIBRARIES})
target_link_options(macphoenixexecutor PRIVATE -Wl,--no-undefined)
