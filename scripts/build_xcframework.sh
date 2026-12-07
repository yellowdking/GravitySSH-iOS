#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

MIN_IOS="16.0"
OUT_DIR="${ROOT_DIR}/build/xcframework"
VER="$(tr -d '\r\n ' < "${ROOT_DIR}/VERSION")"
IFS='.' read -r MAJ MIN PAT <<< "${VER%%-*}"
BUILD_NUM=$(( ${MAJ:-2} * 10000 + ${MIN:-0} * 100 + ${PAT:-0} ))

rm -rf build/ios-device build/ios-sim build/fw-device build/fw-sim "$OUT_DIR"
mkdir -p build/ios-device build/ios-sim "$OUT_DIR"

build_slice() {
  local sdk="$1" goarch="$2" target="$3" out="$4"
  local sdk_path clang_bin
  sdk_path="$(xcrun --sdk "$sdk" --show-sdk-path)"
  clang_bin="$(xcrun --sdk "$sdk" --find clang)"

  echo "==> Building GravityCore (${sdk} / ${goarch} / ${target})..."
  GOOS=ios GOARCH="$goarch" CGO_ENABLED=1 \
  CC="$clang_bin" CXX="${clang_bin}++" \
  CGO_CFLAGS="-isysroot ${sdk_path} -target ${target} -O2" \
  CGO_LDFLAGS="-isysroot ${sdk_path} -target ${target}" \
  go build -buildmode=c-archive -trimpath \
    -o "$out" ./cmd/gravitycore
}

# 1) Physical iPhone / iPad (arm64)
build_slice iphoneos arm64 "arm64-apple-ios${MIN_IOS}" build/ios-device/libGravityCore.a

# 2) iOS Simulator (arm64 Apple Silicon + x86_64 Intel universal fat archive)
build_slice iphonesimulator arm64 "arm64-apple-ios${MIN_IOS}-simulator" build/ios-sim/libGravityCore-arm64.a
build_slice iphonesimulator amd64 "x86_64-apple-ios${MIN_IOS}-simulator" build/ios-sim/libGravityCore-x86_64.a

lipo -create \
  build/ios-sim/libGravityCore-arm64.a \
  build/ios-sim/libGravityCore-x86_64.a \
  -output build/ios-sim/libGravityCore.a

# 3) Package static .framework bundles with Clang modulemaps for Swift @_implementationOnly import GravityCore
make_static_framework() {
  local fw_dir="$1/GravityCore.framework" lib_path="$2" hdr_path="$3" platform_name="$4"
  mkdir -p "${fw_dir}/Headers" "${fw_dir}/Modules"
  cp "$lib_path" "${fw_dir}/GravityCore"
  cp "$hdr_path" "${fw_dir}/Headers/libGravityCore.h"

  cat > "${fw_dir}/Modules/module.modulemap" <<'EOF'
framework module GravityCore {
    header "libGravityCore.h"
    export *
}
EOF

  cat > "${fw_dir}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>GravityCore</string>
  <key>CFBundleIdentifier</key>
  <string>com.yellowdking.gravityssh.core</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>GravityCore</string>
  <key>CFBundlePackageType</key>
  <string>FMWK</string>
  <key>CFBundleShortVersionString</key>
  <string>${VER:-2.1.0}</string>
  <key>CFBundleVersion</key>
  <string>${BUILD_NUM:-20100}</string>
  <key>CFBundleSupportedPlatforms</key>
  <array>
    <string>${platform_name}</string>
  </array>
  <key>MinimumOSVersion</key>
  <string>${MIN_IOS}</string>
</dict>
</plist>
EOF
}

make_static_framework build/fw-device build/ios-device/libGravityCore.a build/ios-device/libGravityCore.h iPhoneOS
make_static_framework build/fw-sim    build/ios-sim/libGravityCore.a    build/ios-sim/libGravityCore-arm64.h iPhoneSimulator

# 4) Assemble static XCFramework
xcodebuild -create-xcframework \
  -framework build/fw-device/GravityCore.framework \
  -framework build/fw-sim/GravityCore.framework \
  -output "${OUT_DIR}/GravityCore.xcframework"

echo "==> Built ${OUT_DIR}/GravityCore.xcframework"
