#!/bin/zsh
# Runs the tests (release build, outside iCloud).
cd "$(dirname "$0")" || exit 1
exec swift test -c release --scratch-path "${SPECTRUM_BUILD_DIR:-$HOME/Developer/Builds/Spectrum-Analyser}/.build" "$@"
