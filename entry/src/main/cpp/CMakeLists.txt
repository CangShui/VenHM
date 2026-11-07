# QuickJS runtime + NAPI bridge for VenHM comic source scripts.
#
# The Flutter build used flutter_qjs (an NDK build of QuickJS plus Dart FFI).
# HarmonyOS has no such binding, so this module compiles the QuickJS sources
# directly into a shared library and exposes them to ArkTS over NAPI.

cmake_minimum_required(VERSION 3.5.0)
project(venera_js C CXX)

set(CMAKE_C_STANDARD 11)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_C_STANDARD_REQUIRED ON)

set(QJS_DIR ${CMAKE_CURRENT_SOURCE_DIR}/quickjs)

# ------------------------------------------------------- reproducible paths
# __FILE__ is compiled into assert messages; without this the produced .so
# carries the absolute build path of the machine that built it. Rewrite both
# the repository root and the cpp subdirectory to stable relative markers.
get_filename_component(VENHM_REPO_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../../.." ABSOLUTE)
set(VENHM_PATH_FLAGS
    "-ffile-prefix-map=${VENHM_REPO_ROOT}/="
    "-ffile-prefix-map=${VENHM_REPO_ROOT}=."
    "-ffile-prefix-map=${CMAKE_CURRENT_SOURCE_DIR}/=entry/src/main/cpp/"
)
add_compile_options(${VENHM_PATH_FLAGS})


# ---------------------------------------------------------------- QuickJS core
add_library(quickjs STATIC
    ${QJS_DIR}/dtoa.c
    ${QJS_DIR}/libregexp.c
    ${QJS_DIR}/libunicode.c
    ${QJS_DIR}/quickjs.c
)
target_include_directories(quickjs PUBLIC ${QJS_DIR})
target_compile_definitions(quickjs PRIVATE
    CONFIG_VERSION="0.17.0"
    _GNU_SOURCE
)
# Source parsing runs through the interpreter even in development builds.
# Retain debug symbols, but do not ship an unoptimized interpreter to devices.
target_compile_options(quickjs PRIVATE "$<$<CONFIG:Debug>:-O2>")
# libm is required for the math builtins; OHOS also provides liblog.
target_link_libraries(quickjs PUBLIC m)

# ------------------------------------------------------------------- NAPI glue
add_library(venera_brotli STATIC
    brotli/c/common/constants.c brotli/c/common/context.c
    brotli/c/common/dictionary.c brotli/c/common/platform.c
    brotli/c/common/shared_dictionary.c brotli/c/common/transform.c
    brotli/c/dec/bit_reader.c brotli/c/dec/decode.c
    brotli/c/dec/huffman.c brotli/c/dec/prefix.c
    brotli/c/dec/state.c brotli/c/dec/static_init.c)
target_include_directories(venera_brotli PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/brotli/c/include")
target_compile_definitions(venera_brotli PRIVATE BROTLI_BUILD_PORTABLE)
set_target_properties(venera_brotli PROPERTIES POSITION_INDEPENDENT_CODE ON)
add_library(venerajs SHARED
    napi_init.cpp
    js_engine.cpp
    isolated_engine.cpp
    worker_napi.cpp
)
target_include_directories(venerajs PRIVATE ${QJS_DIR})
target_link_libraries(venerajs PUBLIC libace_napi.z.so quickjs venera_brotli z)
