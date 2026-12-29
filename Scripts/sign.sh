#!/bin/bash
set -euo pipefail
identity="${MIKROFON_SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
    identity=$(security find-identity -v -p codesigning | awk '/"Apple Development:/{print $2; exit}')
fi
codesign --force --timestamp=none --options runtime --entitlements Resources/Mikrofon.entitlements --sign "${identity:--}" "$1"
codesign --verify --strict "$1"
