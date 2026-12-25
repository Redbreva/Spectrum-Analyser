#!/bin/zsh
# Builds the app and packages it for a GitHub release, in
#   ~/Developer/Builds/Spectrum-Analyser/dist/   (SPECTRUM_BUILD_DIR to change it)
# as Spectrum-Analyser-v<version>-macOS-arm64.dmg, .zip and SHA256SUMS-v<version>.txt.
# Both downloads hold the app and a PDF of the README. The version is the one in bundle_app.sh.
set -euo pipefail

cd "$(dirname "$0")"
VERSION="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' bundle_app.sh)"
BUILD_DIR="${SPECTRUM_BUILD_DIR:-$HOME/Developer/Builds/Spectrum-Analyser}"
DIST="$BUILD_DIR/dist"
NAME="Spectrum-Analyser-v${VERSION}-macOS-arm64"

./bundle_app.sh
./make_readme_pdf.sh

mkdir -p "$DIST"
rm -f "$DIST/$NAME.zip" "$DIST/$NAME.dmg" "$DIST/SHA256SUMS-v$VERSION.txt"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir "$STAGE/$NAME"
ditto --norsrc --noextattr "$BUILD_DIR/Spectrum Analyser.app" "$STAGE/$NAME/Spectrum Analyser.app"
cp "$BUILD_DIR/Spectrum_Analyser_README.pdf" "$STAGE/$NAME/"
(cd "$STAGE" && ditto -c -k --norsrc --noextattr --keepParent "$NAME" "$DIST/$NAME.zip")
ln -s /Applications "$STAGE/$NAME/Applications"
hdiutil create -volname "Spectrum Analyser $VERSION" -srcfolder "$STAGE/$NAME" -ov -format UDZO -fs HFS+ "$DIST/$NAME.dmg" >/dev/null

(cd "$DIST" && shasum -a 256 "$NAME.dmg" "$NAME.zip" > "SHA256SUMS-v$VERSION.txt")
ls -l "$DIST"
cat "$DIST/SHA256SUMS-v$VERSION.txt"
