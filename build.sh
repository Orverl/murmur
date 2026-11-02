#!/bin/zsh
# Builds Murmur.app into ./build.   ./build.sh --zip  also packs build/Murmur-<version>.zip for a release.
set -euo pipefail
cd "$(dirname "$0")"

VERSION=$(cat VERSION)

# whisper.cpp is a ~65 MB prebuilt framework, so it isn't stored in git: fetch the pinned release once and verify it.
WHISPER_TAG=b5454
WHISPER_SHA256=e57f8c48933000acabc13bb913fbe82805d483a2deff692cc6738836bd92393b
if [[ ! -d Vendor/whisper.xcframework ]]; then
    echo "→ Downloading whisper.cpp $WHISPER_TAG…"
    mkdir -p Vendor
    TMP=$(mktemp -d)
    curl -L --fail --progress-bar -o "$TMP/whisper.zip" \
        "https://github.com/ggml-org/whisper.cpp/releases/download/$WHISPER_TAG/whisper-$WHISPER_TAG-xcframework.zip"
    echo "$WHISPER_SHA256  $TMP/whisper.zip" | shasum -a 256 -c - >/dev/null || { echo "✗ checksum mismatch"; exit 1; }
    unzip -q "$TMP/whisper.zip" -d "$TMP"
    mv "$TMP/build-apple/whisper.xcframework" Vendor/
    rm -rf "$TMP"
fi

swift build -c release
BIN=$(swift build -c release --show-bin-path)
APP=build/Murmur.app

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
cp "$BIN/Murmur" "$APP/Contents/MacOS/Murmur"
cp -R Vendor/whisper.xcframework/macos-arm64_x86_64/whisper.framework "$APP/Contents/Frameworks/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
for b in "$BIN"/*.bundle(N); do cp -R "$b" "$APP/Contents/Resources/"; done

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Murmur</string>
    <key>CFBundleDisplayName</key><string>Murmur</string>
    <key>CFBundleIdentifier</key><string>app.murmur.Murmur</string>
    <key>CFBundleExecutable</key><string>Murmur</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleDevelopmentRegion</key><string>ru</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Audio and Video</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array><string>public.audio</string><string>public.movie</string><string>public.audiovisual-content</string></array>
        </dict>
    </array>
    <key>NSAudioCaptureUsageDescription</key><string>Murmur записывает звук собеседников во время созвонов, чтобы расшифровать разговор.</string>
    <key>NSMicrophoneUsageDescription</key><string>Murmur записывает звук с микрофона для расшифровки.</string>
</dict>
</plist>
PLIST

# Ad-hoc signature: enough to run locally. Releases without an Apple Developer ID need the
# "right-click → Open" step described in the README.
codesign --force --deep --sign - "$APP" >/dev/null
echo "Built $APP ($VERSION)"

if [[ "${1:-}" == "--zip" ]]; then
    (cd build && rm -f "Murmur-$VERSION.zip" && ditto -c -k --keepParent Murmur.app "Murmur-$VERSION.zip")
    echo "Packed build/Murmur-$VERSION.zip"
fi
