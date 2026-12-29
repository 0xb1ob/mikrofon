#!/bin/bash
# Local only. Uses fixed transcripts, the shipped defaults, and Apple's fm CLI.
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/toolchain.sh
if [[ ! -x /usr/bin/fm ]]; then
    echo "This benchmark needs the Apple Foundation Models CLI (/usr/bin/fm)." >&2
    exit 1
fi
mkdir -p .build/cleanup-benchmark
xcrun swiftc -O Sources/Mikrofon/{Cleanup,Configuration,Keychain,OpenAI,Transcriber,TextProcessing}.swift \
    Tests/CleanupBenchmark/main.swift -o .build/cleanup-benchmark/instant
/usr/bin/python3 -u Tests/CleanupBenchmark/compare.py
