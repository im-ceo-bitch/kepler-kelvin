#!/bin/bash
set -euo pipefail
[[ "$(uname -s)" == Darwin ]] || { echo 'macOS required' >&2; exit 1; }
cd "$(dirname "$0")"
mkdir -p build
/usr/bin/xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -parse-as-library -O ComputerControl.swift InstantLearning.swift -o build/kelvin-computer
/usr/bin/codesign --force --sign - --identifier ac.kelvin.computer build/kelvin-computer
printf '%s\n' "$PWD/build/kelvin-computer"
