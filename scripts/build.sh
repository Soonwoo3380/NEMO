#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="${NEMO_OUTPUT:-네모.app}/Contents"
mkdir -p "$app/MacOS" "$app/Resources" .build/modules data/cache Demo
chmod 700 data
if [[ ! -x .venv/bin/python ]]; then
    "${NEMO_PYTHON:-/opt/homebrew/bin/python3}" -m venv .venv
fi
if ! cmp -s requirements.txt .venv/.nemo-requirements; then
    .venv/bin/python -m pip install --disable-pip-version-check -r requirements.txt
    cp requirements.txt .venv/.nemo-requirements
fi
if [[ ! -e .env ]]; then (umask 077; cp .env.example .env); fi
export CLANG_MODULE_CACHE_PATH="$PWD/.build/modules"
cp Native/Info.plist "$app/Info.plist"
swiftc -parse-as-library -swift-version 5 -module-cache-path .build/modules -target arm64-apple-macos14.0 Native/StatusGlyph.swift scripts/art.swift -o .build/art
.build/art
iconutil -c icns .build/Nemo.iconset -o "$app/Resources/NemoSquare.icns"
swiftc -swift-version 5 -module-cache-path .build/modules -target arm64-apple-macos14.0 Native/*.swift -o "$app/MacOS/Nemo"
codesign -s - --force "${app%/Contents}"
codesign --verify --strict "${app%/Contents}"
