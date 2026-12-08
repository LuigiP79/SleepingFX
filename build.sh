#!/bin/zsh
# Builds SleepingFX.app without xcodebuild (works even if Xcode's first-launch
# components are not installed). Usage: ./build.sh [debug|release]
set -euo pipefail
cd "$(dirname "$0")"

CONFIG="${1:-release}"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
TARGET_VERSION="14.2"
OUT="build/$CONFIG"
APP="$OUT/SleepingFX.app"
OBJ="$OUT/obj"

if [[ "$CONFIG" == "debug" ]]; then
  SWIFT_OPT=(-Onone -g -DDEBUG); CLANG_OPT=(-O0 -g)
else
  SWIFT_OPT=(-O); CLANG_OPT=(-O2)
fi

rm -rf "$APP" "$OBJ"
mkdir -p "$OBJ" "$APP/Contents/MacOS" "$APP/Contents/Resources"

ARCHS=(arm64 x86_64)
BINARIES=()
for ARCH in $ARCHS; do
  T="$ARCH-apple-macos$TARGET_VERSION"
  xcrun clang -target "$T" -isysroot "$SDK" -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter \
    "${CLANG_OPT[@]}" -c SleepingFX/Audio/SFXIOEngine.m -o "$OBJ/SFXIOEngine-$ARCH.o"

  xcrun swiftc -target "$T" -sdk "$SDK" -swift-version 5 -parse-as-library \
    "${SWIFT_OPT[@]}" \
    -import-objc-header SleepingFX/Audio/SleepingFX-Bridging-Header.h \
    -module-name SleepingFX \
    $(find SleepingFX -name '*.swift' | sort) \
    "$OBJ/SFXIOEngine-$ARCH.o" \
    -framework AppKit -framework SwiftUI -framework CoreAudio -framework AudioToolbox \
    -framework AVFoundation -framework CoreAudioKit -framework Accelerate -framework ServiceManagement -framework Carbon \
    -o "$OBJ/SleepingFX-$ARCH"
  BINARIES+=("$OBJ/SleepingFX-$ARCH")
done

lipo -create "${BINARIES[@]}" -output "$APP/Contents/MacOS/SleepingFX"
cp SleepingFX/Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
[[ -f SleepingFX/Resources/AppIcon.icns ]] && cp SleepingFX/Resources/AppIcon.icns "$APP/Contents/Resources/"
cp -R SleepingFX/Resources/*.lproj "$APP/Contents/Resources/"

codesign --force --sign - --entitlements SleepingFX/SleepingFX.entitlements --timestamp=none "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
