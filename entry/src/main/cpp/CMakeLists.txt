cmake_minimum_required(VERSION 3.22)
project(dfaudio)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# OHOS(musl) 无 cpu_set_t/pthread_setaffinity_np，ggml 走通用兜底
add_compile_definitions(__OHOS__)

add_library(dfaudio SHARED
        dfaudio_napi.cpp
        whisper_bridge.cpp
        zip_reader.cpp)

# whisper.cpp：ggml 交叉编译到 arm64
set(WHISPER_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(WHISPER_CURL OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
add_subdirectory(third_party/whisper.cpp)

target_include_directories(dfaudio PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}
        ${CMAKE_CURRENT_SOURCE_DIR}/third_party/whisper.cpp/include)

target_link_libraries(dfaudio PUBLIC
        libace_napi.z.so
        libhilog_ndk.z.so
        whisper
        z)
