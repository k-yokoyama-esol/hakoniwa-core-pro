# Build the Rust Hakoniwa core through Corrosion and expose the generated
# ABI include root.
#
# Corrosion (https://github.com/corrosion-rs/corrosion, "marrying Rust and
# CMake") imports the crate's cdylib as a real CMake build-graph dependency,
# so `cmake --build` runs `cargo build` whenever any Rust source, the
# manifest, or the corrosion-set environment (the HAKO_* build limits and
# CARGO_TARGET_DIR) changes — no configure-time cargo invocation, no mtime
# staleness heuristics, no limit-signature cache.
#
# The crate publishes a flat C ABI (#[no_mangle] extern "C" + opaque
# handles); cbindgen generates the declaration headers and the header-only
# C++ adapters from it (see hakoniwa-core-rs/build.rs). build.rs honours the
# HAKO_ABI_INCLUDE_DIR environment override, which we point inside the CMake
# build tree — so the generated headers, the cargo artifacts (Corrosion's own
# --target-dir under ${CMAKE_BINARY_DIR}/cargo) and the copied .so all live
# with the other CMake outputs, and the crate checkout stays clean. The C++
# pro layer compiles the same sources against either backend
# (hakoniwa-core-pro HAKO_CORE_IMPL).

# Path to the Rust crate. Default mirrors the workspace layout; override with
# -DHAKONIWA_CORE_RS_DIR=... if the crate lives elsewhere.
if(NOT DEFINED HAKONIWA_CORE_RS_DIR)
    set(HAKONIWA_CORE_RS_DIR
        "${HAKO_CORE_PRO_SOURCE_DIR}/../hakoniwa-core-rs"
        CACHE PATH "Path to the Rust hakoniwa-core-rs crate")
endif()

find_program(HAKO_CARGO_EXENAME cargo REQUIRED)

include(FetchContent)
FetchContent_Declare(
    Corrosion
    GIT_REPOSITORY https://github.com/corrosion-rs/corrosion.git
    GIT_TAG v0.6.1
)
FetchContent_MakeAvailable(Corrosion)

# Import the cdylib (CMake target = lib name `hakoniwa_core`). The project
# builds with an empty CMAKE_BUILD_TYPE by design (a forced Release would
# leak -DNDEBUG into the C++ side and compile out HAKO_ASSERT), while the
# simulation hot path wants cargo's release profile — pin the profile here.
corrosion_import_crate(
    MANIFEST_PATH "${HAKONIWA_CORE_RS_DIR}/Cargo.toml"
    CRATES hakoniwa-core-rs
    PROFILE release
)

# All Rust build output stays inside the CMake build tree — nothing is
# written into the crate checkout:
#  - cargo artifacts: Corrosion's own target dir (${CMAKE_BINARY_DIR}/cargo/…)
#  - the cdylib copy Corrosion places next to the other CMake libraries
#    (${CMAKE_BINARY_DIR}/libhakoniwa_core.so) — this is what we link and
#    install; DT_NEEDED stays the basename (the cdylib has no SONAME)
#  - the generated ABI headers: build.rs honours the HAKO_ABI_INCLUDE_DIR
#    environment override (hakoniwa-core-rs), pointed at the build tree.
set(HAKO_RUST_SO_PATH "${CMAKE_BINARY_DIR}/libhakoniwa_core.so")
set(HAKO_ABI_INCLUDE_DIR "${CMAKE_BINARY_DIR}/hako-abi/include")
file(MAKE_DIRECTORY "${HAKO_ABI_INCLUDE_DIR}")

# Propagate the CMake-defined build limits to the Rust crate so the generated
# shared-memory layouts match the C++ side exactly. The crate reads them via
# option_env! and build.rs declares rerun-if-env-changed, so changing a limit
# re-runs cargo automatically (the ABI guard the manual integration needed a
# signature cache for).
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
        list(APPEND _hako_limit_env "${_hako_limit_var}=${${_hako_limit_var}}")
    endif()
endforeach()
# build.rs emits the generated headers (cbindgen output + the compatibility
# faces) into HAKO_ABI_INCLUDE_DIR when set, so the ABI header root lives in
# the CMake build tree like every other artifact. The HAKO_* limits are
# passed the same way; build.rs declares rerun-if-env-changed for them, so
# changing -DHAKO_DATA_MAX_ASSET_NUM re-runs cargo automatically.
corrosion_set_env_vars(hakoniwa_core
    HAKO_ABI_INCLUDE_DIR=${HAKO_ABI_INCLUDE_DIR}
    ${_hako_limit_env})

message(STATUS "Hakoniwa Rust crate : ${HAKONIWA_CORE_RS_DIR}")
message(STATUS "Hakoniwa Rust .so   : ${HAKO_RUST_SO_PATH}")
message(STATUS "Hakoniwa ABI include: ${HAKO_ABI_INCLUDE_DIR}")

# INTERFACE library: consumers link it to pull in both the Rust cdylib and
# the generated ABI include root (stable-name C++ faces + hako_abi_*.hpp
# adapters). The .so is linked as -lhakoniwa_core from the build-tree
# directory where Corrosion copies it: the cargo cdylib carries no SONAME,
# and linking the bare -l form (not the absolute imported path, as
# corrosion's imported target would do) keeps DT_NEEDED at the basename,
# matching the install convention (.so.1 + symlink) and the historical
# behavior. The explicit dependency on the cargo build target keeps
# `cmake --build` correctly ordered.
#
# BUILD vs INSTALL: the install interface links -lhakoniwa_core resolved
# from the install libdir (the exported package must never bake build-machine
# paths) and reads the headers from the installed include/hakoniwa/abi root.
add_library(hakoniwa_core_rs INTERFACE)
target_include_directories(
    hakoniwa_core_rs INTERFACE
    "$<BUILD_INTERFACE:${HAKO_ABI_INCLUDE_DIR}>"
    "$<INSTALL_INTERFACE:${CMAKE_INSTALL_INCLUDEDIR}/hakoniwa/abi>")
target_link_directories(
    hakoniwa_core_rs INTERFACE
    "$<BUILD_INTERFACE:${CMAKE_BINARY_DIR}>")
target_link_libraries(
    hakoniwa_core_rs INTERFACE
    "$<BUILD_INTERFACE:-lhakoniwa_core>"
    "$<INSTALL_INTERFACE:-lhakoniwa_core>")
add_dependencies(hakoniwa_core_rs cargo-build_hakoniwa_core)
