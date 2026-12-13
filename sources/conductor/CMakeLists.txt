set(HAKO_CMAKE_VERSION ${HAKO_CMAKE_VERSION})

project(hako-conductor
    LANGUAGES C CXX
)

message(STATUS "CMAKE_VERSION:${CMAKE_VERSION}" )

set(OS_TYPE "posix")
if(WIN32)
    set(OS_TYPE "win")
endif(WIN32)
MESSAGE(STATUS "OS_TYPE=" ${OS_TYPE})


if(WIN32)
add_library(
    conductor STATIC
    src/hako_conductor.cpp
    src/hako_conductor_impl.cpp
)
else()
add_library(
    conductor SHARED
    src/hako_conductor.cpp
    src/hako_conductor_impl.cpp
)
endif()
target_link_libraries(
    conductor 
    hako
)
if(HAKO_CORE_IMPL_RUST)
    # libhakoniwa_core.so carries no SONAME, so the runtime loader resolves
    # it by basename. Corrosion copies the cargo cdylib into the top of the
    # CMake build tree; give the build tree an RPATH there so tests /
    # examples run before `make install`.
    set_target_properties(conductor PROPERTIES
        BUILD_RPATH "${CMAKE_BINARY_DIR}")
endif()

target_include_directories(
    conductor
    PRIVATE /usr/local/include
    PRIVATE ${HAKO_INC_DIR}
    PRIVATE ${HAKO_CORE_BACKEND_INCLUDE_DIRS}
    PRIVATE ${HAKO_CORE_PRO_SOURCE_DIR}/core/include
    PRIVATE ${nlohmann_json_SOURCE_DIR}/single_include
)
set_target_properties(conductor PROPERTIES VERSION 1.0.0 SOVERSION 1)

install(TARGETS conductor
    EXPORT hakoniwa-core-targets
    RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR}
    LIBRARY DESTINATION ${CMAKE_INSTALL_LIBDIR}
    ARCHIVE DESTINATION ${CMAKE_INSTALL_LIBDIR}
    INCLUDES DESTINATION ${CMAKE_INSTALL_INCLUDEDIR}
)
