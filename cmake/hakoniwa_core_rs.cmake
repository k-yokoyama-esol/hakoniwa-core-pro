# Locate / build the Rust Hakoniwa core cdylib and expose the generated ABI
# include root.
#
# The Rust crate `hakoniwa-core-rs` publishes a flat C ABI (`#[no_mangle]
# extern "C"` + opaque handles); cbindgen generates the declaration headers
# and the header-only C++ adapters from it (see hakoniwa-core-rs/build.rs).
# There is no C++-ABI bridge anymore (the former cxx integration, its
# generated glue, and the staged cxx runtime were removed), so this helper
# only has to turn the crate into a CMake INTERFACE library that links the
# Rust `.so` and propagates the generated include directory to downstream
# targets (hako/conductor/shakoc/command).
#
# The crate is *vendored* inside the workspace and checked out as a git
# submodule, so this file treats `HAKONIWA_CORE_RS_DIR` as a fixed source path
# (like the other subdirectories) rather than something that has to be found at
# configure time.

# Path to the Rust crate. Default mirrors the workspace layout; override with
# -DHAKONIWA_CORE_RS_DIR=... if the crate lives elsewhere.
if(NOT DEFINED HAKONIWA_CORE_RS_DIR)
    set(HAKONIWA_CORE_RS_DIR
        "${HAKO_CORE_PRO_SOURCE_DIR}/../hakoniwa-core-rs"
        CACHE PATH "Path to the Rust hakoniwa-core-rs crate")
endif()

find_program(HAKO_CARGO_EXENAME cargo REQUIRED)

# Cargo profile for the cdylib. Deliberately NOT tied to CMAKE_BUILD_TYPE:
# the project's historical C++ build compiles with an empty build type
# (-O2 + the cmake-options flags, assertions left to the source), and
# forcing Release here would leak -DNDEBUG/-O3 into every C++ target,
# silently disabling HAKO_ASSERT in the pro layer only in rs mode. The
# Rust core is always built in its release profile (the simulation hot
# path); the C++ flag set stays byte-identical across backends.
set(HAKO_CARGO_PROFILE "release")

# Build the crate once, emitting artifacts into a fixed target directory next to
# the crate. Using CARGO_TARGET_DIR keeps the workspace build dir out of the way
# and gives us stable, predictable artifact paths below.
set(HAKO_CARGO_TARGET_DIR
    "${HAKONIWA_CORE_RS_DIR}/target")
# Platform artifact names. A cargo cdylib emits libhakoniwa_core.so on POSIX
# and hakoniwa_core.dll (plus the MSVC import library hakoniwa_core.dll.lib)
# on Windows. C++ consumers link the import library on Windows and the .so
# elsewhere; HAKO_RUST_SO_PATH always points at the loadable binary that is
# installed (lib/ on POSIX, bin/ on Windows).
if(WIN32)
    set(HAKO_RUST_SO_PATH
        "${HAKO_CARGO_TARGET_DIR}/${HAKO_CARGO_PROFILE}/hakoniwa_core.dll")
    set(HAKO_RUST_IMPLIB_PATH
        "${HAKO_CARGO_TARGET_DIR}/${HAKO_CARGO_PROFILE}/hakoniwa_core.dll.lib")
    set(HAKO_RUST_LINK_PATH "${HAKO_RUST_IMPLIB_PATH}")
else()
    set(HAKO_RUST_SO_PATH
        "${HAKO_CARGO_TARGET_DIR}/${HAKO_CARGO_PROFILE}/libhakoniwa_core.so")
    set(HAKO_RUST_IMPLIB_PATH "")
    set(HAKO_RUST_LINK_PATH "${HAKO_RUST_SO_PATH}")
endif()
# The build script generates the flat C ABI headers (hako_core.h / hako_abi.h
# + the hako_abi_*.hpp adapters) from the crate's #[no_mangle] extern "C"
# surface via cbindgen (see hakoniwa-core-rs/build.rs + cbindgen.toml). This
# replaces the hand-written mirrors, so the declarations the pro layer
# compiles against can never drift from the symbols the .so actually exports.
# Profile-independent so the path is stable across profiles.
set(HAKO_ABI_INCLUDE_DIR
    "${HAKO_CARGO_TARGET_DIR}/hako-abi/include")

message(STATUS "Hakoniwa Rust crate : ${HAKONIWA_CORE_RS_DIR}")
message(STATUS "Hakoniwa Rust .so   : ${HAKO_RUST_SO_PATH}")
message(STATUS "Hakoniwa ABI include: ${HAKO_ABI_INCLUDE_DIR}")

# Propagate the CMake-defined build limits to the Rust crate so the generated
# shared-memory layouts match the C++ side exactly. These `#define` values feed
# the master-data / service-table layouts; a plain `cargo build` (no CMake)
# would otherwise fall back to the crate defaults (e.g. 16 assets) and produce
# an ABI mismatch with the C++ conductor. Exported into the environment of every
# cargo invocation below (before the build runs).
foreach(_hako_limit_var IN ITEMS
    HAKO_DATA_MAX_ASSET_NUM
    HAKO_PDU_CHANNEL_MAX
    HAKO_RECV_EVENT_MAX
    HAKO_SERVICE_CLIENT_MAX
    HAKO_SERVICE_MAX
    HAKO_CLIENT_NAMELEN_MAX
    HAKO_SERVICE_NAMELEN_MAX
)
    if(DEFINED ${_hako_limit_var})
        set(ENV{${_hako_limit_var}} "${${_hako_limit_var}}")
        string(APPEND _hako_limit_signature "${_hako_limit_var}=${${_hako_limit_var}};")
    else()
        string(APPEND _hako_limit_signature "${_hako_limit_var}=;")
    endif()
endforeach()
# Record the build limits the current .so was compiled with. Changing
# -DHAKO_DATA_MAX_ASSET_NUM / -DHAKO_PDU_CHANNEL_MAX (the values Rust reads via
# option_env!) does not touch any source file, so the mtime staleness check
# below cannot see it; without this signature the old .so would be kept and
# silently produce the ABI mismatch AGENTS.md §3-4 warns about.
if(NOT DEFINED HAKO_RUST_SO_LIMIT_SIGNATURE)
    set(HAKO_RUST_SO_LIMIT_SIGNATURE "" CACHE INTERNAL
        "HAKO_* build limits the cached libhakoniwa_core.so was built with")
endif()
set(_hako_limits_changed FALSE)
if(NOT _hako_limit_signature STREQUAL HAKO_RUST_SO_LIMIT_SIGNATURE)
    set(_hako_limits_changed TRUE)
endif()

# Build the crate if the .so is missing or older than the crate sources, so a
# plain `make`/`build.bash` still triggers the Rust build when needed.
if(NOT EXISTS "${HAKO_RUST_SO_PATH}")
    message(STATUS "Rust .so not built yet; running cargo build")
    execute_process(
        COMMAND "${HAKO_CARGO_EXENAME}" build --profile release
        WORKING_DIRECTORY "${HAKONIWA_CORE_RS_DIR}"
        RESULT_VARIABLE _hako_cargo_result
        OUTPUT_VARIABLE _hako_cargo_output
        ERROR_VARIABLE _hako_cargo_error)
    if(NOT _hako_cargo_result EQUAL 0)
        message(FATAL_ERROR
            "cargo build failed (exit ${_hako_cargo_result}):\n${_hako_cargo_output}\n${_hako_cargo_error}")
    endif()
elseif(_hako_limits_changed)
    message(STATUS "HAKO_* build limits changed; rebuilding Rust .so")
    execute_process(
        COMMAND "${HAKO_CARGO_EXENAME}" build --profile release
        WORKING_DIRECTORY "${HAKONIWA_CORE_RS_DIR}"
        RESULT_VARIABLE _hako_cargo_result
        OUTPUT_VARIABLE _hako_cargo_output
        ERROR_VARIABLE _hako_cargo_error)
    if(NOT _hako_cargo_result EQUAL 0)
        message(FATAL_ERROR
            "cargo build failed (exit ${_hako_cargo_result}):\n${_hako_cargo_output}\n${_hako_cargo_error}")
    endif()
else()
    # Watch every crate input: the manifest trio plus ALL Rust sources.
    # A fixed file list (the old 5 paths) silently missed edits under
    # src/**/*.rs, leaving a stale .so in the tree. build.bash re-runs
    # configure on every build, so the GLOB is re-evaluated each time.
    file(GLOB_RECURSE _hako_rs_sources
        "${HAKONIWA_CORE_RS_DIR}/src/*.rs"
        "${HAKONIWA_CORE_RS_DIR}/tests/*.rs")
    set(_hako_rs_inputs
        "${HAKONIWA_CORE_RS_DIR}/Cargo.toml"
        "${HAKONIWA_CORE_RS_DIR}/Cargo.lock"
        "${HAKONIWA_CORE_RS_DIR}/build.rs"
        "${HAKONIWA_CORE_RS_DIR}/cbindgen.toml"
        ${_hako_rs_sources})
    # Rebuild when any source is newer than the .so.
    foreach(_src IN LISTS _hako_rs_inputs)
        if(EXISTS "${_src}" AND "${_src}" IS_NEWER_THAN "${HAKO_RUST_SO_PATH}")
            message(STATUS "Rust source ${_src} is newer; rebuilding .so")
            execute_process(
                COMMAND "${HAKO_CARGO_EXENAME}" build --profile release
                WORKING_DIRECTORY "${HAKONIWA_CORE_RS_DIR}"
                RESULT_VARIABLE _hako_cargo_result
                OUTPUT_VARIABLE _hako_cargo_output
                ERROR_VARIABLE _hako_cargo_error)
            if(NOT _hako_cargo_result EQUAL 0)
                message(FATAL_ERROR
                    "cargo build failed (exit ${_hako_cargo_result}):\n${_hako_cargo_output}\n${_hako_cargo_error}")
            endif()
            break()
        endif()
    endforeach()
endif()

if(NOT EXISTS "${HAKO_RUST_SO_PATH}")
    message(FATAL_ERROR
        "cargo build did not produce ${HAKO_RUST_SO_PATH}")
endif()
set(HAKO_RUST_SO_LIMIT_SIGNATURE "${_hako_limit_signature}" CACHE INTERNAL
    "HAKO_* build limits the cached libhakoniwa_core.so was built with" FORCE)

# INTERFACE library: consumers link it to pull in both the Rust .so and the
# generated flat-C-ABI include root (hako_core.h + the header-only
# hako_abi_*.hpp adapters + the stable-name C++ faces). Everything the C++
# side needs from the core is a plain `extern "C"` symbol exported by the
# .so, so no glue translation unit is compiled anywhere — the include dir is
# a PUBLIC usage requirement (the adapters are header-only), and the .so
# link propagates to every consumer.
#
# BUILD vs INSTALL interface: the build tree links the cargo artifact by
# absolute path; the *installed* package must not bake that path into the
# exported targets (it points into the build machine's source tree), so the
# install interface uses `-lhakoniwa_core` resolved from the install libdir
# (every consumer also links libconductor / libshakoc, which sit in the same
# directory and bring it onto the linker search path), plus the installed
# header root include/hakoniwa/abi (see the install rules in the root
# CMakeLists.txt).
add_library(hakoniwa_core_rs INTERFACE)
target_include_directories(
    hakoniwa_core_rs INTERFACE
    "$<BUILD_INTERFACE:${HAKO_ABI_INCLUDE_DIR}>"
    "$<INSTALL_INTERFACE:${CMAKE_INSTALL_INCLUDEDIR}/hakoniwa/abi>")
target_link_directories(
    hakoniwa_core_rs INTERFACE
    "$<BUILD_INTERFACE:${HAKO_CARGO_TARGET_DIR}/${HAKO_CARGO_PROFILE}>")
target_link_libraries(
    hakoniwa_core_rs INTERFACE
    "$<BUILD_INTERFACE:${HAKO_RUST_LINK_PATH}>"
    "$<INSTALL_INTERFACE:-lhakoniwa_core>")
