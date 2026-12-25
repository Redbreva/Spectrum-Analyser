#!/bin/zsh
# Makes README.md into ~/Developer/Builds/Spectrum-Analyser/Spectrum_Analyser_README.pdf
# (SPECTRUM_BUILD_DIR to change the folder). Needs pandoc and Google Chrome.
set -euo pipefail

cd "$(dirname "$0")"
BUILD_DIR="${SPECTRUM_BUILD_DIR:-$HOME/Developer/Builds/Spectrum-Analyser}"
PDF="$BUILD_DIR/Spectrum_Analyser_README.pdf"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
mkdir -p "$BUILD_DIR"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

pandoc README.md -f markdown+lists_without_preceding_blankline --syntax-highlighting=none -t html5 --standalone --embed-resources \
    --css docs/readme.css --metadata pagetitle="Spectrum Analyser" --metadata lang=en-GB -o "$WORK/readme.html"
rm -f "$PDF"
"$CHROME" --headless --disable-gpu --no-first-run --user-data-dir="$WORK/chrome" --no-pdf-header-footer \
    --print-to-pdf="$PDF" "file://$WORK/readme.html" 2>/dev/null
[[ -s "$PDF" ]]
echo "Made $PDF"
