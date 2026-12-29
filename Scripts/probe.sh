#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=.build/probe/Mikrofon.app
mkdir -p "$app/Contents/MacOS"
cp Resources/Info.plist "$app/Contents/"
sentence="The blue notebook is on the desk."
if [[ " $* " == *" --short "* ]]; then
    sentence="Thank you."
fi
if [[ " $* " == *" --technical "* ]]; then
    sentence="Please open the GitHub issue, then check the SwiftUI preview in Xcode."
fi
say -v Samantha -o .build/speech.aiff "$sentence"
afconvert -f WAVE -d LEI16@24000 -c 1 .build/speech.aiff .build/speech.wav
swiftc Sources/Mikrofon/{Cleanup,Configuration,Keychain,OpenAI,Transcriber,TextProcessing}.swift Scripts/Probe.swift -o "$app/Contents/MacOS/Mikrofon"
Scripts/sign.sh "$app"
"$app/Contents/MacOS/Mikrofon" "$@"
