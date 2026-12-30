#!/bin/zsh
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
APP="$DIR/DualAudio.app"
DIST="$DIR/dist"

SOURCES=(
    "$DIR/Sources/RingBuffer.swift"
    "$DIR/Sources/Localization.swift"
    "$DIR/Sources/AudioDeviceManager.swift"
    "$DIR/Sources/DualAudioEngine.swift"
    "$DIR/Sources/DualAudioApp.swift"
)

FRAMEWORKS=(
    -framework SwiftUI
    -framework AppKit
    -framework Combine
    -framework CoreAudio
    -framework AudioToolbox
    -framework ServiceManagement
)

compile_arch() {
    local arch="$1"
    local out_bin="$2"
    echo "Compiling DualAudio for $arch (macOS 14.2+)..."
    swiftc -O \
        -parse-as-library \
        -target "${arch}-apple-macosx14.2" \
        "${FRAMEWORKS[@]}" \
        "${SOURCES[@]}" \
        -o "$out_bin"
}

bundle_app() {
    local app_path="$1"
    local bin_src="$2"
    rm -rf "$app_path"
    mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
    cp "$DIR/Info.plist" "$app_path/Contents/Info.plist"
    cp "$bin_src" "$app_path/Contents/MacOS/DualAudio"
    codesign --force --deep --sign - "$app_path"
}

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

compile_arch arm64 "$TMP_DIR/DualAudio-arm64"
compile_arch x86_64 "$TMP_DIR/DualAudio-x86_64"

echo "Creating Universal binary (arm64 + x86_64)..."
lipo -create "$TMP_DIR/DualAudio-arm64" "$TMP_DIR/DualAudio-x86_64" -output "$TMP_DIR/DualAudio-universal"
lipo -info "$TMP_DIR/DualAudio-universal"

bundle_app "$APP" "$TMP_DIR/DualAudio-universal"
echo "Done: $APP"

if [[ "${1:-}" == "--release" ]]; then
    VERSION="1.0.0"
    rm -rf "$DIST"
    mkdir -p "$DIST"

    # Universal zip
    ditto -c -k --sequesterRsrc --keepParent "$APP" "$DIST/DualAudio-v${VERSION}-macOS-universal.zip"

    # arm64 zip
    bundle_app "$TMP_DIR/arm64/DualAudio.app" "$TMP_DIR/DualAudio-arm64"
    ditto -c -k --sequesterRsrc --keepParent "$TMP_DIR/arm64/DualAudio.app" "$DIST/DualAudio-v${VERSION}-macOS-arm64.zip"

    # x86_64 zip
    bundle_app "$TMP_DIR/x86_64/DualAudio.app" "$TMP_DIR/DualAudio-x86_64"
    ditto -c -k --sequesterRsrc --keepParent "$TMP_DIR/x86_64/DualAudio.app" "$DIST/DualAudio-v${VERSION}-macOS-x86_64.zip"

    echo "Release archives created in $DIST:"
    ls -lh "$DIST"
fi
