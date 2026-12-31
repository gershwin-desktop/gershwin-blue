# Not Qt.  mac-phoenix's ROM machine needs only a few names of it, which the
# headers in include/ stand in for.
if(NOT TARGET Qt6::Core)
  add_library(Qt6::Core INTERFACE IMPORTED)
  set_target_properties(Qt6::Core PROPERTIES
    INTERFACE_INCLUDE_DIRECTORIES "${CMAKE_CURRENT_LIST_DIR}/include")
endif()
set(Qt6_FOUND TRUE)
