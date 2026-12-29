#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/toolchain.sh
deck="${1:-$HOME/Applications/Clipdeck.app}"
mkdir -p .build
root="$(mktemp -d "$PWD/.build/clipdeck-test.XXXXXXXX")"
trap 'rm -rf "$root"' EXIT
app="$root/Mikrofon.app"
mkdir -p "$app/Contents/MacOS"
cp Resources/Info.plist "$app/Contents/"
xcrun swiftc -O Sources/Mikrofon/Clipdeck.swift Tests/ClipdeckFixture/Check.swift -o "$app/Contents/MacOS/Mikrofon"
Scripts/sign.sh "$app"
export HOME="$root/fixture-home" CFFIXED_USER_HOME="$root/fixture-home"
mkdir -p "$HOME/Library/Preferences" "$HOME/Library/Application Support"
python3 - <<'PY'
from pathlib import Path
import os, plistlib
prefs = Path(os.environ['CFFIXED_USER_HOME']) / 'Library/Preferences/app.clipdeck.mac.plist'
prefs.write_bytes(plistlib.dumps({'started': True}))
PY
"$app/Contents/MacOS/Mikrofon" "$deck" "$HOME"
python3 - <<'PY'
from pathlib import Path
import os, plistlib, sqlite3
path = Path(os.environ['CFFIXED_USER_HOME']) / 'Library/Application Support/Clipdeck/history.sqlite3'
with sqlite3.connect(path.as_uri() + '?mode=ro', uri=True) as db:
    assert db.execute('SELECT name FROM boards').fetchall() == [('Microphone',)]
    rows = db.execute('SELECT app,bundle,pinned,payload FROM clips JOIN boards ON boards.id=clips.board').fetchall()
    assert len(rows) == 2
    for app, source, pin, payload in rows:
        assert (app, source, pin) == ('Mikrofon', 'local.mikrofon.dictation', 1)
        assert plistlib.loads(payload)['text'] == 'Mikrofon sample 🌏\nOnly a test.'
print("One Microphone board, two pins, and no duplicate on retry.")
PY
