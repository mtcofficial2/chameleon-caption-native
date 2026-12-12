cmake_minimum_required(VERSION 3.22)
project(chameleon_android LANGUAGES C CXX)
set(CHAMELEON_BUILD_TESTS OFF CACHE BOOL "" FORCE)
# Add -DCHAMELEON_WITH_FFMPEG=ON -DCHAMELEON_FFMPEG_ROOT=<prebuilt FFmpeg with h264_mediacodec> to enable MP4 export.
add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/../../../../../.. chameleon_core_build)
add_library(chameleon_jni SHARED texture_bridge.cpp)
set(CC_ROOT ${CMAKE_CURRENT_SOURCE_DIR}/../../../../../..)
target_include_directories(chameleon_jni PRIVATE ${CC_ROOT}/include)
target_link_libraries(chameleon_jni PRIVATE chameleon_core android log)
