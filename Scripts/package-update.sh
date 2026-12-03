#!/bin/bash
set -euo pipefail

if [[ $# != 3 ]]; then
    echo "Usage: $0 Kontur.app release-notes.md new-output-directory" >&2
    exit 64
fi
app="$1"
notes="$2"
output="$3"
[[ "$(basename "$app")" == Kontur.app ]]
/usr/bin/codesign --verify --deep --strict "$app"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
build="$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")"
plutil -extract KonturUpdatePublicKey raw "$app/Contents/Info.plist" >/dev/null
mkdir "$output"
/usr/bin/ditto -c -k --keepParent "$app" "$output/Kontur-update.zip"
python3 - "$output" "$notes" "$version" "$build" <<'PYTHON'
import hashlib
import json
from pathlib import Path
import sys

output = Path(sys.argv[1])
notes = Path(sys.argv[2]).read_bytes()
notes.decode("utf-8")
with (output / "Kontur-update.zip").open("rb") as archive:
    checksum = hashlib.file_digest(archive, "sha256").hexdigest()
manifest = {
    "version": sys.argv[3],
    "build": int(sys.argv[4]),
    "archiveSHA256": checksum,
    "notesSHA256": hashlib.sha256(notes).hexdigest(),
}
(output / "Kontur-update.json").write_text(json.dumps(manifest) + "\n", encoding="utf-8")
PYTHON
