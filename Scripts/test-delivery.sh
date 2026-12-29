#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/toolchain.sh
testdir="$PWD/.build/paste-fixture"
app="$testdir/Mikrofon.app"
mkdir -p "$app/Contents/MacOS"
printf '%s\n' '{"name":"mikrofon-paste-fixture","private":true,"version":"1.0.0","main":"index.js"}' > "$testdir/package.json"
cp Tests/DeliveryFixture/{index.js,editor.html} "$testdir/"
cp Resources/Info.plist "$app/Contents/"
xcrun swiftc -O Sources/Mikrofon/Delivery.swift Sources/Mikrofon/{Configuration,Cleanup,Keychain,OpenAI,TextProcessing}.swift Tests/DeliveryFixture/Check.swift -o "$app/Contents/MacOS/Mikrofon"
Scripts/sign.sh "$app"
cd "$testdir"
export ELECTRON_CACHE="$PWD/cache"
if [[ ! -x ./node_modules/.bin/electron ]]; then
    npm install --no-fund --no-audit --no-save electron@45.8.2
fi
./node_modules/.bin/electron . "$@"
