#!/bin/zsh
# Builds "Spectrum Analyser.app" (release) outside iCloud Drive, in
#   ~/Developer/Builds/Spectrum-Analyser/   (SPECTRUM_BUILD_DIR=<dir> to change it)
# with SwiftPM's build folder beside it. Nothing is built in the repo.
set -euo pipefail

cd "$(dirname "$0")"
BUILD_DIR="${SPECTRUM_BUILD_DIR:-$HOME/Developer/Builds/Spectrum-Analyser}"
APP_NAME="Spectrum Analyser.app"
BUNDLE_ID="uk.co.redbreva.spectrum-analyser"
VERSION="0.1.0"
BUILD_NUM="1"
mkdir -p "$BUILD_DIR"

BUILD_FLAGS=(--scratch-path "$BUILD_DIR/.build")
swift build -c release --product SpectrumAnalyserApp "${BUILD_FLAGS[@]}"
BIN_PATH="$(swift build -c release --show-bin-path "${BUILD_FLAGS[@]}")/SpectrumAnalyserApp"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/$APP_NAME"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_PATH" "$APP/Contents/MacOS/SpectrumAnalyserApp"

"$BIN_PATH" --icon "$WORK/AppIcon.png"
ICONSET="$WORK/AppIcon.iconset"
mkdir -p "$ICONSET"
for sz in 16 32 128 256 512; do
    sips -s format png -z "$sz" "$sz" "$WORK/AppIcon.png" --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
    sz2=$((sz * 2))
    sips -s format png -z "$sz2" "$sz2" "$WORK/AppIcon.png" --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>SpectrumAnalyserApp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleDisplayName</key>
    <string>Spectrum Analyser</string>
    <key>CFBundleName</key>
    <string>Spectrum Analyser</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>en_GB</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUM}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.4</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.music</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAudioCaptureUsageDescription</key>
    <string>Spectrum Analyser listens to the sound your apps are playing so that it can show and equalise it. Nothing is recorded or sent anywhere.</string>
    <key>NSHumanReadableCopyright</key>
    <string>A graphic equaliser and spectrum analyser for any app playing sound on this Mac.</string>
</dict>
</plist>
PLIST
printf 'APPL????' > "$APP/Contents/PkgInfo"

# There is no Apple developer certificate on this Mac, so the signature is a local one. Naming the
# app by its identifier lets macOS remember the sound permission from one build to the next;
# without this it would ask again after every rebuild.
xattr -cr "$APP"
codesign --force -s - --identifier "$BUNDLE_ID" -r="designated => identifier \"$BUNDLE_ID\"" "$APP"
codesign --verify --strict "$APP"

rm -rf "$BUILD_DIR/$APP_NAME"
ditto --norsrc --noextattr "$APP" "$BUILD_DIR/$APP_NAME"
echo "Built $BUILD_DIR/$APP_NAME"
