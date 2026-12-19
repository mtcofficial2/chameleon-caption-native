cmake_minimum_required(VERSION 3.22)
project(chameleon_android LANGUAGES C CXX)
set(CHAMELEON_BUILD_TESTS OFF CACHE BOOL "" FORCE)
# Add -DCHAMELEON_WITH_FFMPEG=ON -DCHAMELEON_FFMPEG_ROOT=<prebuilt FFmpeg with h264_mediacodec> to enable MP4 export.
add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/../../../../../.. chameleon_core_build)
add_library(chameleon_jni SHARED texture_bridge.cpp audio_jni.cpp overlay_jni.cpp native_gl_compositor.cpp gl_jni.cpp audio_mix_jni.cpp)
set(CC_ROOT ${CMAKE_CURRENT_SOURCE_DIR}/../../../../../..)
target_include_directories(chameleon_jni PRIVATE ${CC_ROOT}/include ${CC_ROOT}/core ${CMAKE_CURRENT_SOURCE_DIR})
target_compile_options(chameleon_jni PRIVATE -O3 -DNDEBUG)
target_link_libraries(chameleon_jni PRIVATE chameleon_core android log GLESv2 EGL mediandk)

# ---- On-device Auto-caption: vendored whisper.cpp v1.7.4 (CPU only, NEON, no OpenMP) ----
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)        # NDK OpenMP needs libomp.so in the APK; ggml's own threadpool is enough
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
set(GGML_LLAMAFILE OFF CACHE BOOL "" FORCE)
# GGML_CPU_ARM_ARCH left empty: plain ARMv8-A NEON runs on every arm64 phone (dotprod would SIGILL on Cortex-A53-only devices).
set(WHISPER_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)  # ggml + whisper linked statically into one .so
add_subdirectory(${CC_ROOT}/third_party/whisper.cpp whisper_build EXCLUDE_FROM_ALL)
foreach(t ggml ggml-base ggml-cpu whisper)
  if(TARGET ${t})
    target_compile_options(${t} PRIVATE -O3)
  endif()
endforeach()
add_library(chameleon_whisper SHARED whisper_jni.cpp)
target_compile_options(chameleon_whisper PRIVATE -O3)
target_link_libraries(chameleon_whisper PRIVATE whisper cc_subtitle android log)
target_link_options(chameleon_whisper PRIVATE -Wl,--gc-sections -Wl,-z,max-page-size=16384)
