# JNI wrapper around libopus 1.6.1 (Xiph.Org, BSD-3-Clause).
# Built from the sources fetched by scripts/fetch-libopus.sh; DNN features (Deep PLC, DRED, OSCE)
# are disabled. Classic packet loss concealment and in-band FEC remain available.
cmake_minimum_required(VERSION 3.22.1)
project(watchptt_opus C)

if(NOT WATCHPTT_OPUS_DIR OR NOT EXISTS "${WATCHPTT_OPUS_DIR}/include/opus.h")
  message(FATAL_ERROR
    "libopus sources not found at '${WATCHPTT_OPUS_DIR}'. "
    "Run scripts/fetch-libopus.sh in the repository root first.")
endif()

set(OPUS_BUILD_SHARED_LIBRARY OFF CACHE BOOL "" FORCE)
set(OPUS_BUILD_TESTING OFF CACHE BOOL "" FORCE)
set(OPUS_BUILD_PROGRAMS OFF CACHE BOOL "" FORCE)
set(OPUS_INSTALL_PKG_CONFIG_MODULE OFF CACHE BOOL "" FORCE)
set(OPUS_INSTALL_CMAKE_CONFIG_MODULE OFF CACHE BOOL "" FORCE)
set(OPUS_CUSTOM_MODES OFF CACHE BOOL "" FORCE)
set(OPUS_DRED OFF CACHE BOOL "" FORCE)
set(OPUS_OSCE OFF CACHE BOOL "" FORCE)
set(OPUS_DEEP_PLC OFF CACHE BOOL "" FORCE)
set(BUILD_TESTING OFF CACHE BOOL "" FORCE)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

add_subdirectory("${WATCHPTT_OPUS_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/libopus" EXCLUDE_FROM_ALL)

add_library(watchptt_opus SHARED opus_jni.c)
target_link_libraries(watchptt_opus PRIVATE opus log)
target_compile_options(watchptt_opus PRIVATE -Wall -Wextra -fvisibility=hidden)
# 16 KB page alignment of the ELF segments (NDK r28 already defaults to it; kept explicit).
target_link_options(watchptt_opus PRIVATE "-Wl,-z,max-page-size=16384" "-Wl,--gc-sections" "-Wl,--exclude-libs,ALL")
