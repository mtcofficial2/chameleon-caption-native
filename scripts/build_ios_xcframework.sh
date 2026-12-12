#!/usr/bin/env bash
# Builds the C++20 core as an XCFramework for iOS device + simulator (macOS with Xcode).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build-ios"
for SDK in iphoneos iphonesimulator; do
  cmake -S "$ROOT" -B "$OUT/$SDK" -G Xcode -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=$SDK -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 -DCHAMELEON_BUILD_TESTS=OFF "$@"
  cmake --build "$OUT/$SDK" --config Release --target chameleon_core_static
done
xcodebuild -create-xcframework \
  -library "$OUT/iphoneos/core/Release-iphoneos/libchameleon_core_static.a" -headers "$ROOT/include" \
  -library "$OUT/iphonesimulator/core/Release-iphonesimulator/libchameleon_core_static.a" -headers "$ROOT/include" \
  -output "$ROOT/app/ios/ChameleonCore.xcframework"
echo "Add app/ios/ChameleonCore.xcframework, ChameleonTexture.swift and ChameleonBridge.mm to the Runner target."
