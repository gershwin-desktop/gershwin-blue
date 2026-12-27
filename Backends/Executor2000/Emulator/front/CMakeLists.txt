# Blue's front end for Executor, copied to src/config/front-ends/blue.
find_package(ALSA REQUIRED)
add_library(front-end-blue default_vdriver.h blue.h blue.cpp windows.cpp sound.h sound.cpp)
target_link_libraries(front-end-blue syn68k romlib ALSA::ALSA)
target_include_directories(front-end-blue PUBLIC . PRIVATE ${ALSA_INCLUDE_DIRS})
