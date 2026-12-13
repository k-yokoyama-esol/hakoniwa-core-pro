set(HAKO_CMAKE_VERSION 3.20)
cmake_minimum_required(VERSION ${HAKO_CMAKE_VERSION})
cmake_policy(SET CMP0135 NEW)

project(hakoniwa-core-pro
    VERSION 1.4.0
    DESCRIPTION "hakoniwa-core-pro project"
    LANGUAGES C CXX
)
set(HAKO_CORE_PRO_VERSION "${PROJECT_VERSION}")

# Define the standard install directory variables before any subdirectory creates
# install/export usage requirements. In particular, assets and shakoc publish
# INSTALL_INTERFACE paths based on CMAKE_INSTALL_INCLUDEDIR.
include(GNUInstallDirs)

enable_testing()

set(HAKO_CORE_SOURCE_DIR "${PROJECT_SOURCE_DIR}/hakoniwa-core-cpp")
set(HAKO_PDU_SOURCE_DIR "${PROJECT_SOURCE_DIR}/hakoniwa-pdu-registry/pdu/types")
set(HAKO_INC_DIR "${PROJECT_SOURCE_DIR}/include")
set(HAKO_CORE_PRO_SOURCE_DIR "${PROJECT_SOURCE_DIR}/sources")
set(
    HAKO_BUILD_DEFAULTS_FILE
    "${PROJECT_SOURCE_DIR}/cmake/hako_build_defaults.conf"
    CACHE FILEPATH
    "Path to the native Hakoniwa build defaults file"
)

function(hako_load_build_defaults defaults_file prefix)
    if(NOT EXISTS "${defaults_file}")
        message(FATAL_ERROR "Hakoniwa build defaults file not found: ${defaults_file}")
    endif()

    file(STRINGS "${defaults_file}" _hako_default_lines)
    foreach(_line IN LISTS _hako_default_lines)
        string(STRIP "${_line}" _line)
        if(_line STREQUAL "" OR _line MATCHES "^#")
            continue()
        endif()
        if(NOT _line MATCHES "^([A-Z0-9_]+)=([0-9]+)$")
            message(FATAL_ERROR "Invalid build default entry: ${_line}")
        endif()
        set(${prefix}${CMAKE_MATCH_1} "${CMAKE_MATCH_2}" PARENT_SCOPE)
    endforeach()
endfunction()

function(hako_set_cache_default variable_name default_value docstring)
    if(NOT DEFINED ${variable_name})
        set(${variable_name} "${default_value}" CACHE STRING "${docstring}")
    endif()
endfunction()

hako_load_build_defaults("${HAKO_BUILD_DEFAULTS_FILE}" "HAKO_DEFAULT_")
hako_set_cache_default(HAKO_DATA_MAX_ASSET_NUM "${HAKO_DEFAULT_HAKO_DATA_MAX_ASSET_NUM}" "Maximum number of Hakoniwa assets")
hako_set_cache_default(HAKO_PDU_CHANNEL_MAX "${HAKO_DEFAULT_HAKO_PDU_CHANNEL_MAX}" "Maximum number of Hakoniwa PDU channels")
hako_set_cache_default(HAKO_RECV_EVENT_MAX "${HAKO_DEFAULT_HAKO_RECV_EVENT_MAX}" "Maximum number of Hakoniwa receive events")
hako_set_cache_default(HAKO_SERVICE_CLIENT_MAX "${HAKO_DEFAULT_HAKO_SERVICE_CLIENT_MAX}" "Maximum number of Hakoniwa service client channels")
hako_set_cache_default(HAKO_SERVICE_MAX "${HAKO_DEFAULT_HAKO_SERVICE_MAX}" "Maximum number of Hakoniwa services")
hako_set_cache_default(HAKO_CLIENT_NAMELEN_MAX "${HAKO_DEFAULT_HAKO_CLIENT_NAMELEN_MAX}" "Maximum client name length in Hakoniwa service tables")
hako_set_cache_default(HAKO_SERVICE_NAMELEN_MAX "${HAKO_DEFAULT_HAKO_SERVICE_NAMELEN_MAX}" "Maximum service name length in Hakoniwa service tables")

# These values define shared-memory and service-table ABI layouts.  Apply them
# at the repository root so every target that includes Core data headers uses
# the same layout, including command tools, tests, and targets that compile
# Core sources directly outside sources/core.
foreach(_hako_limit_var IN ITEMS
    HAKO_DATA_MAX_ASSET_NUM
    HAKO_PDU_CHANNEL_MAX
    HAKO_RECV_EVENT_MAX
    HAKO_SERVICE_CLIENT_MAX
    HAKO_SERVICE_MAX
    HAKO_CLIENT_NAMELEN_MAX
    HAKO_SERVICE_NAMELEN_MAX
)
    add_compile_definitions(${_hako_limit_var}=${${_hako_limit_var}})
endforeach()

message(STATUS
    "Hakoniwa build limits: "
    "asset_num=${HAKO_DATA_MAX_ASSET_NUM} "
    "channel_max=${HAKO_PDU_CHANNEL_MAX} "
    "recv_event_max=${HAKO_RECV_EVENT_MAX} "
    "service_client_max=${HAKO_SERVICE_CLIENT_MAX} "
    "service_max=${HAKO_SERVICE_MAX} "
    "client_namelen_max=${HAKO_CLIENT_NAMELEN_MAX} "
    "service_namelen_max=${HAKO_SERVICE_NAMELEN_MAX}"
)

if (DEFINED HAKO_CLIENT_OPTION_FILEPATH)
    MESSAGE(STATUS "Using custom CMake options from ${HAKO_CLIENT_OPTION_FILEPATH}")
    include(${HAKO_CLIENT_OPTION_FILEPATH})
else()
    MESSAGE(STATUS "Using default CMake options")
    include(cmake-options/default-cmake-options.cmake)
endif()

MESSAGE(STATUS "HAKO_CORE_EXTENSION: ${HAKO_CORE_EXTENSION}")

if(APPLE AND CMAKE_HOST_SYSTEM_PROCESSOR STREQUAL "arm64")
    set(CMAKE_OSX_ARCHITECTURES "arm64")
endif()
message(STATUS "CMAKE_SYSTEM_PROCESSOR: ${CMAKE_SYSTEM_PROCESSOR}")
message(STATUS "CMAKE_OSX_ARCHITECTURES: ${CMAKE_OSX_ARCHITECTURES}")

message(STATUS "BUILD_TYPE" ${BUILD_TYPE})
message(STATUS "GCOV" ${GCOV})

message(STATUS "CMAKE_C_FLAGS" ${CMAKE_C_FLAGS})
message(STATUS "CMAKE_CXX_FLAGS" ${CMAKE_CXX_FLAGS})

# Experimental Windows-only opt-in: build the Core library `hako` as one
# hako.dll that every Core consumer (conductor, assets, shakoc, hakopy,
# hako-cmd) imports, instead of each module carrying its own static copy of the
# process-global Core state (see #64, #90, #92). Default OFF keeps the
# historical static Core library. The option is ignored outside Windows so the
# POSIX build graph never changes.
option(
    HAKO_CORE_SHARED
    "Build the Core library hako as a shared library (hako.dll) on Windows"
    OFF
)
set(HAKO_CORE_SHARED_EFFECTIVE OFF)
if(HAKO_CORE_SHARED)
    if(WIN32)
        set(HAKO_CORE_SHARED_EFFECTIVE ON)
        message(STATUS "HAKO_CORE_SHARED: building the Core library as hako.dll")
    else()
        message(STATUS "HAKO_CORE_SHARED is Windows-only and is ignored on ${CMAKE_SYSTEM_NAME}")
    endif()
endif()

# Communication-layer backend switch.
#   hakoniwa-core-cpp : the historical C++ core (submodule hakoniwa-core-cpp,
#                       compiled into the static `hako` library). DEFAULT.
#   hakoniwa-core-rs  : the Rust port (submodule hakoniwa-core-rs) built as the
#                       cdylib libhakoniwa_core.so. The pro layer keeps its
#                       business logic in C++ and reaches the core through the
#                       cbindgen-generated flat C ABI + the generated stable
#                       name C++ faces (hako-abi/include in the build tree),
#                       so no pro-layer source is swapped: the backend is
#                       selected by the include path + link line only.
set(HAKO_CORE_IMPL "hakoniwa-core-cpp" CACHE STRING
    "Communication-layer backend: hakoniwa-core-cpp or hakoniwa-core-rs")
set_property(CACHE HAKO_CORE_IMPL PROPERTY STRINGS
    hakoniwa-core-cpp hakoniwa-core-rs)
if(NOT HAKO_CORE_IMPL MATCHES "^(hakoniwa-core-cpp|hakoniwa-core-rs)$")
    message(FATAL_ERROR
        "HAKO_CORE_IMPL must be 'hakoniwa-core-cpp' or 'hakoniwa-core-rs', "
        "got '${HAKO_CORE_IMPL}'")
endif()
set(HAKO_CORE_IMPL_RUST OFF)
if(HAKO_CORE_IMPL STREQUAL "hakoniwa-core-rs")
    if(WIN32)
        message(FATAL_ERROR
            "HAKO_CORE_IMPL=hakoniwa-core-rs is not supported on Windows yet; "
            "use -DHAKO_CORE_IMPL=hakoniwa-core-cpp")
    endif()
    if(APPLE)
        # The cargo cdylib is libhakoniwa_core.dylib on macOS, while the
        # integration (cmake/hakoniwa_core_rs.cmake artifact paths, the
        # .so.1 + symlink install convention) is Linux-specific and has no
        # macOS verification yet. Fail with a clear message instead of a
        # confusing "cargo did not produce ... .so" later.
        message(FATAL_ERROR
            "HAKO_CORE_IMPL=hakoniwa-core-rs is only supported on Linux for "
            "now (macOS dylib naming/install_name support is not implemented); "
            "use -DHAKO_CORE_IMPL=hakoniwa-core-cpp")
    endif()
    set(HAKO_CORE_IMPL_RUST ON)
endif()
message(STATUS "HAKO_CORE_IMPL: ${HAKO_CORE_IMPL}")

# Backend-specific include roots for C++ consumers.
#   cpp: the hakoniwa-core-cpp source tree (public + internal headers).
#   rs : the generated ABI include root (stable-name C++ faces +
#        hako_abi_*.hpp adapters), published by the crate's build.rs.
# Consumers MUST use this variable instead of hard-coding
# ${HAKO_CORE_SOURCE_DIR} paths: leaving the core-cpp tree on the search
# path in rs mode would let the C++ headers win over the generated faces
# by include-order accident (and vice versa).
if(NOT HAKO_CORE_IMPL_RUST)
    set(HAKO_CORE_BACKEND_INCLUDE_DIRS
        "${HAKO_CORE_SOURCE_DIR}/src/include"
        "${HAKO_CORE_SOURCE_DIR}/src/hako"
    )
endif()

# pkg-config: in rs mode every consumer of libconductor/libshakoc/libhako
# also needs the Rust cdylib at link time (DT_NEEDED alone is not enough for
# a static link line), so -lhakoniwa_core joins the Libs list. Empty in cpp
# mode keeps the historical .pc byte-identical.
set(HAKO_PC_EXTRA_LIBS "")
if(HAKO_CORE_IMPL_RUST)
    set(HAKO_PC_EXTRA_LIBS " -lhakoniwa_core")
endif()

# Relocatable install RPATH (Business Pack Foundation design 4.2: no absolute
# paths baked into artifacts). Installed libraries and tools find each other
# relative to their own location, so a stale system copy of libassets or
# libconductor is not picked up when no library search path is set. The
# Foundation's LD_LIBRARY_PATH / DYLD_LIBRARY_PATH still take precedence
# (RUNPATH). Debian packaging passes CMAKE_SKIP_RPATH=ON and gets none.
if(APPLE)
    set(CMAKE_INSTALL_RPATH "@loader_path;@loader_path/../lib")
elseif(UNIX)
    set(CMAKE_INSTALL_RPATH "$ORIGIN;$ORIGIN/../lib")
endif()

if(HAKO_CORE_IMPL_RUST)
    # Build / locate the Rust Hakoniwa core cdylib and expose its generated
    # ABI include root (target/hako-abi/include: hako_core.h, the hako_abi_*.hpp
    # adapters and the stable-name hako/*.hpp C++ faces). The INTERFACE library
    # `hakoniwa_core_rs` carries both the .so link line and the include dir, so
    # the pro layer compiles unchanged against either backend. This must run
    # before the source subdirectories so the target is visible to all of them.
    add_compile_definitions(HAKO_CORE_IMPL_RUST=1)
    include(cmake/hakoniwa_core_rs.cmake)
endif()

add_subdirectory(sources/core)
option(HAKO_CORE_PRO_BUILD_COMMAND "Build hakoniwa-core-pro command tools" ON)
if(HAKO_CORE_PRO_BUILD_COMMAND)
add_subdirectory(sources/command)
endif()
add_subdirectory(sources/assets/callback)
add_subdirectory(sources/assets/polling)
add_subdirectory(sources/conductor)
option(HAKO_CORE_PRO_BUILD_EXAMPLES "Build hakoniwa-core-pro examples" ON)
if(HAKO_CORE_PRO_BUILD_EXAMPLES)
add_subdirectory(examples)
endif()
option(HAKO_CORE_PRO_BUILD_PYTHON_BINDINGS "Build hakoniwa-core-pro python bindings" ON)
if(HAKO_CORE_PRO_BUILD_PYTHON_BINDINGS AND NOT "${CMAKE_CXX_FLAGS}" MATCHES "-m32")
add_subdirectory(sources/assets/bindings/python)
endif()
option(HAKO_ENABLE_GTEST "Enable GTest-based tests for hakoniwa-core-pro" ON)
if(HAKO_ENABLE_GTEST)
add_subdirectory(tests/cpp)
endif()

# Run the Rust crate's own test suite (unit + ABI-layout) as a ctest entry.
# A single cargo invocation exercises every test binary, so the whole suite is
# a single ctest entry. Use `cargo test` (debug, not `--release`) because that
# is the profile the hako_assert macro is intended to gate and the ABI-layout
# tests are only registered in the default profile.
if(HAKO_CORE_IMPL_RUST)
    option(HAKO_ENABLE_RUST_TESTS "Run the Rust crate test suite via ctest" ON)
    if(HAKO_ENABLE_RUST_TESTS)
        add_test(
            NAME RustCoreTests
            COMMAND ${HAKO_CARGO_EXENAME} test --workspace --color never
            WORKING_DIRECTORY "${HAKONIWA_CORE_RS_DIR}"
        )
        # Keep the crate checkout clean: the test build (debug profile, its
        # own target dir under the CMake build tree) must not write into
        # hakoniwa-core-rs/target/ the way a bare `cargo test` would.
        set_tests_properties(RustCoreTests PROPERTIES
            TIMEOUT 180
            ENVIRONMENT "CARGO_TARGET_DIR=${CMAKE_BINARY_DIR}/cargo/test-target"
        )
    endif()
endif()

# For pkg-config support
configure_file(
  cmake/hakoniwa-core.pc.in
  ${CMAKE_BINARY_DIR}/hakoniwa-core.pc
  @ONLY
)
install(
  FILES ${CMAKE_BINARY_DIR}/hakoniwa-core.pc
  DESTINATION ${CMAKE_INSTALL_LIBDIR}/pkgconfig
)

# For find_package support
include(CMakePackageConfigHelpers)

install(EXPORT hakoniwa-core-targets
  FILE hakoniwa-core-targets.cmake
  NAMESPACE hakoniwa-core::
  DESTINATION lib/cmake/hakoniwa-core
)

configure_package_config_file(
  cmake/hakoniwa-coreConfig.cmake.in
  ${CMAKE_BINARY_DIR}/hakoniwa-coreConfig.cmake
  INSTALL_DESTINATION lib/cmake/hakoniwa-core
  PATH_VARS CMAKE_INSTALL_PREFIX
)

install(
  FILES ${CMAKE_BINARY_DIR}/hakoniwa-coreConfig.cmake
  DESTINATION lib/cmake/hakoniwa-core
)

# Install hakonwia core header files
file(GLOB HAKO_ROOT_HEADERS
    "${PROJECT_SOURCE_DIR}/include/*.h*"
)
install(
  FILES ${HAKO_ROOT_HEADERS}
  DESTINATION include/hakoniwa
)

# Install PDU header files
install(
    DIRECTORY ${PROJECT_SOURCE_DIR}/hakoniwa-pdu-registry/pdu/types/
    DESTINATION include/hakoniwa/pdu
)

# Keep the historical system-wide location by default. CI, packaging, and
# relocatable installs may override this with a relative path such as
# "etc/hakoniwa", which is then resolved under CMAKE_INSTALL_PREFIX.
set(HAKO_CORE_CONFIG_INSTALL_DIR "/etc/hakoniwa" CACHE STRING
    "Install destination for cpp_core_config.json (absolute or relative to CMAKE_INSTALL_PREFIX)")
set(HAKO_CORE_MMAP_PATH "/var/lib/hakoniwa/mmap" CACHE STRING
    "Runtime mmap directory written to cpp_core_config.json")
configure_file(
    ${PROJECT_SOURCE_DIR}/cmake/cpp_core_config.json.in
    ${CMAKE_BINARY_DIR}/cpp_core_config.json
    @ONLY
)

# Install core config file
install(
    FILES ${CMAKE_BINARY_DIR}/cpp_core_config.json
    DESTINATION "${HAKO_CORE_CONFIG_INSTALL_DIR}"
)

# Install PDU offset files
install(
    DIRECTORY ${PROJECT_SOURCE_DIR}/hakoniwa-pdu-registry/pdu/offset/
    DESTINATION share/hakoniwa/offset
)

if(HAKO_CORE_IMPL_RUST)
# The C++ targets depend on the Rust core INTERFACE library (generated faces +
# libhakoniwa_core.so). It must be part of the exported install set so that
# downstream find_package consumers pick up both the include root and the .so
# link line, matching the conductor dependency.
install(TARGETS hakoniwa_core_rs EXPORT hakoniwa-core-targets)

# Ship the Rust cdylib itself. conductor / shakoc / hako-cmd carry a
# DT_NEEDED entry for `libhakoniwa_core.so` (the crate emits no SONAME, so
# the loader resolves it by basename). In the build tree that works via the
# BUILD_RPATH added in sources/conductor; once installed there is no RPATH
# left pointing into the crate, so the .so must live on the default loader
# search path (${CMAKE_INSTALL_LIBDIR}). Without this rule, any install
# outside the build tree needs a manual LD_LIBRARY_PATH.
#
# Proper shared-library convention on POSIX: the versioned real file
# `libhakoniwa_core.so.1` plus the unversioned symlink `libhakoniwa_core.so`
# pointing at it. The versioned name matches what dpkg shlibdeps / packaging
# expect and lets a future SONAME bump coexist.
# The symlink is made with file(CREATE_LINK ... SYMBOLIC) inside
# install(CODE): install(COMPONENT) FILES entries resolve DESTDIR at
# generate time (wrong for debuild staging), while the CODE block runs
# at install time and honours $ENV{DESTDIR}. Any stale entry is removed
# first so re-installs do not fail on "File exists".
install(
  FILES ${HAKO_RUST_SO_PATH}
  DESTINATION ${CMAKE_INSTALL_LIBDIR}
  RENAME libhakoniwa_core.so.1
  PERMISSIONS OWNER_READ OWNER_WRITE GROUP_READ WORLD_READ
)
install(CODE "
  set(_hako_libdir \"\$ENV{DESTDIR}\${CMAKE_INSTALL_PREFIX}/${CMAKE_INSTALL_LIBDIR}\")
  file(REMOVE \"\${_hako_libdir}/libhakoniwa_core.so\")
  file(CREATE_LINK libhakoniwa_core.so.1
    \"\${_hako_libdir}/libhakoniwa_core.so\" SYMBOLIC)
" COMPONENT Runtime)

# Ship the generated ABI headers (flat C ABI + header-only C++ adapters +
# the stable-name compatibility faces) so installed consumers — including
# the exported hakoniwa_core_rs INSTALL_INTERFACE — can compile against the
# Rust core. Directory install (not a GLOB): also captures the nested
# types/ data/ config/ utils/ core/ face trees published by build.rs.
install(
  DIRECTORY ${HAKO_ABI_INCLUDE_DIR}/
  DESTINATION ${CMAKE_INSTALL_INCLUDEDIR}/hakoniwa/abi
  FILES_MATCHING PATTERN "*.h*"
)
endif()
