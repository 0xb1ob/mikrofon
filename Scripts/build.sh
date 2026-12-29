#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/toolchain.sh
xcrun swift build -c release
bin="$(xcrun swift build -c release --show-bin-path)"
app=".build/Mikrofon.app"
mkdir -p "$app/Contents/"{MacOS,Resources} .build/AppIcon.iconset
xcrun swift Scripts/Icon.swift
iconutil -c icns .build/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"
cp Resources/Info.plist "$app/Contents/"
cp "$bin/Mikrofon" "$app/Contents/MacOS/"
strip -x "$app/Contents/MacOS/Mikrofon"
Scripts/sign.sh "$app"
if [[ "${1:-}" == "--install" ]]; then
    target="$HOME/Applications/Mikrofon.app"
    mkdir -p "$HOME/Applications"
    if [[ -e "$target" ]]; then
        id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$target/Contents/Info.plist")
        [[ "$id" == local.mikrofon.dictation ]] || { echo "Different app already installed." >&2; exit 1; }
        if pgrep -x Mikrofon >/dev/null; then
            echo "Quit Mikrofon before installing." >&2
            exit 1
        fi
    fi
    ditto "$app" "$target"
    codesign --verify --strict "$target"
    echo "$target"
else
    echo "$PWD/$app"
fi
