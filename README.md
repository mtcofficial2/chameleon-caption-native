# Chameleon Caption Studio — Native (C++20 + Flutter/Impeller)

A 100% native rebuild of caption-maker. **No HTML, CSS, JavaScript, WebView, Electron, Capacitor or Flutter web target.** Every edit, layout, text render, thumbnail and PNG/MP4 export runs **on the phone** inside the C++20 core; there is no server-side media processing.

**v2.2.5** installs beside the Capacitor app (`app.chameleon.caption`) and beside earlier native releases. Android application id `com.chameleon.chameleon_studio.native`, iOS bundle id `com.chameleon.chameleonStudio.native`, launcher name **Chameleon Native**. Sign-in still returns through `chameleon://auth/callback` (no Supabase redirect change). Pasting or sharing an X/Twitter link that contains a video or GIF downloads the best MP4 and opens a video project whose headline is the post text. A photo-only post opens a photo project. The publisher bar sits flush on the headline box; the source/credit row is no longer drawn (old files still open). The classic blue footer band stays.

## Layout
~~~
include/chameleon_core.h   Stable extern "C" ABI (opaque handles, callbacks, caller-frees strings)
core/document              DesignDocument v1 (.chameleon.json verbatim), validation (mirrors validate.ts),
                           starters, video settings, command undo/redo, unified templates
core/layout                Text shaper abstraction (built-in metrics | FreeType), wrap, auto-fit, snap guides
core/render                Premultiplied RGBA raster, fixed BitmapPool (2-4 frames), cached caption overlay, PNG
core/video                 Export plan (1080/720 cap, never upscale, 3-min trim), bounded decode->composite->encode
                           pipeline, byte-budget LRU, FFmpeg source/sink (h264_mediacodec / h264_videotoolbox / software)
core/storage               SQLite: designs, templates (all 3 formats), preferences, media refs, sync queue
core/ffi                   C ABI implementation (per-handle mutex, thread-local errors)
core/tests                 GoogleTest suite (31 tests, end-to-end MP4 export when FFmpeg is enabled)
app/                       Flutter (Impeller) app: dart:ffi bindings, dark studio UI, Android/iOS texture glue
third_party/               Vendored SQLite, nlohmann/json, stb_image(_write), GoogleTest
~~~

## UX fixes vs the web app
- Accurate font labels (System Sans vs Figtree; the Figtree chip sets "figtree").
- Photo copy says photos sync when signed in; video clips are local-only (enforced in SQLite and the sync policy).
- One Templates sheet for Text card, Photo graphic and Video post; Save as template works for all three; applying keeps clip, trim, photo and headline.
- Account is a real bottom-bar destination, so the active indicator moves to it.

## Build and test the core
~~~
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release   # Linux/macOS: add -DCHAMELEON_WITH_FFMPEG=ON -DCHAMELEON_WITH_FREETYPE=ON
cmake --build build && ctest --test-dir build --output-on-failure
cmake -S . -B build-asan -G Ninja -DCMAKE_BUILD_TYPE=Debug -DCHAMELEON_SANITIZERS=address,undefined && cmake --build build-asan && ctest --test-dir build-asan
~~~
Windows: powershell -ExecutionPolicy Bypass -File scripts\verify_windows.ps1 (MSVC Build Tools + Android SDK CMake/Ninja + Flutter).

## Flutter app
~~~
cd app
flutter pub get && flutter analyze && flutter test
CHAMELEON_CORE_LIB=../build/core/libchameleon_core.so flutter test   # also runs the real dart:ffi test
flutter run -d <android-device>   # the NDK builds the core via android/app/src/main/cpp/CMakeLists.txt
~~~
iOS (macOS + Xcode): scripts/build_ios_xcframework.sh, then add ChameleonCore.xcframework, ChameleonTexture.swift and ChameleonBridge.mm to Runner.
MP4 export on phones needs a prebuilt FFmpeg (Android: --enable-mediacodec --enable-jni; iOS: VideoToolbox) passed via -DCHAMELEON_WITH_FFMPEG=ON -DCHAMELEON_FFMPEG_ROOT=...

## Next steps
Audio passthrough in MP4 export; filmstrip thumbnails in the trimmer UI; image/video pickers; bundled OFL font files registered with cc_fonts_register; Supabase deep-link sign-in; switch the preview to the Texture widget by default after on-device checks.
