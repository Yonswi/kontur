#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if (( $# > 1 )); then
    echo "Usage: Scripts/package-public-source.sh [path/to/output.zip]" >&2
    exit 64
fi

if ! command -v gitleaks >/dev/null; then
    echo "Install Gitleaks before packaging public sources." >&2
    exit 69
fi

output="${1:-dist/Kontur-public-source.zip}"
if [[ "$output" != *.zip || -e "$output" || -L "$output" ]]; then
    echo "Choose a new output path ending in .zip." >&2
    exit 73
fi
mkdir -p "$(dirname "$output")"
work="$(mktemp -d "$(dirname "$output")/.kontur-source.XXXXXX")"
work="$(cd "$work" && pwd -P)"
trap 'rm -rf "$work"' EXIT
payload="$work/source"
mkdir "$payload"

python3 - "$payload" <<'PYTHON'
import os
import re
import stat
import struct
import sys
from pathlib import Path

payload = Path(sys.argv[1])
documents = (
    ".gitattributes", ".gitignore", "LICENSE", "README.md", "PRIVACY.md", "RELEASE.md", "SECURITY.md",
    "TERMS.md", "THIRD_PARTY.md", "CHANGELOG.md", "PUBLISH.md",
)
public_trees = ("Sources", "Scripts", "NetworkHelper", "Vendor", ".github/workflows")
cover = Path("docs/kontur-cover.png")
excluded_directories = {"__pycache__", "build", "DerivedData", "dist", "xcuserdata", "secrets", "credentials"}
excluded_suffixes = {
    ".app", ".a", ".cer", ".dmg", ".dylib", ".env", ".jks", ".kdbx", ".key", ".keystore", ".log",
    ".mobileprovision", ".o", ".p8", ".p12", ".pem", ".pfx", ".pkcs12", ".provisionprofile",
    ".pyc", ".xcuserstate", ".zip",
}
home_path = re.compile(
    rb"(?:/(?:Users|home)/|[A-Za-z]:[\\/]Users[\\/])[A-Za-z0-9._-]+"
)

def require_local_path(path):
    if path.resolve(strict=True) != path.absolute():
        raise SystemExit(f"Symbolic link in public source path: {path}")


def copy_public_file(source):
    require_local_path(source)
    mode = source.lstat().st_mode
    if not stat.S_ISREG(mode):
        raise SystemExit(f"Public source must be a regular file: {source}")
    content = source.read_bytes()
    if source == cover:
        if not content.startswith(b"\x89PNG\r\n\x1a\n"):
            raise SystemExit("Invalid README cover")
        offset = 8
        while offset + 12 <= len(content):
            length, kind = struct.unpack_from(">I4s", content, offset)
            offset += length + 12
            if kind not in (b"IHDR", b"IDAT", b"IEND") or offset > len(content):
                raise SystemExit("README cover contains unexpected PNG data")
            if kind == b"IEND" and offset == len(content):
                break
        else:
            raise SystemExit("Incomplete README cover")
    elif b"\0" in content:
        raise SystemExit(f"Binary file found in public source tree: {source}")
    if home_path.search(content):
        raise SystemExit(f"Absolute home path found in: {source}")
    destination = payload / source
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_bytes(content)
    destination.chmod(0o755 if mode & 0o111 else 0o644)


for name in (*documents, cover):
    copy_public_file(Path(name))

for name in public_trees:
    root = Path(name)
    require_local_path(root)
    if not stat.S_ISDIR(root.lstat().st_mode):
        raise SystemExit(f"Public source directory must be a real directory: {root}")
    for directory, subdirectories, files in os.walk(root):
        for child in sorted(subdirectories + files):
            path = Path(directory) / child
            if path.is_symlink():
                raise SystemExit(f"Symbolic link found in public source tree: {path}")
        subdirectories[:] = sorted(
            child for child in subdirectories
            if not child.startswith(".")
            and child not in excluded_directories
            and Path(child).suffix.lower() not in excluded_suffixes
        )
        for child in sorted(files):
            if not child.startswith(".") and Path(child).suffix.lower() not in excluded_suffixes:
                copy_public_file(Path(directory) / child)
PYTHON

touch "$work/gitleaks-ignore"
if ! env -u GITLEAKS_CONFIG -u GITLEAKS_CONFIG_TOML gitleaks dir \
    --redact=100 --no-banner --no-color --ignore-gitleaks-allow \
    --gitleaks-ignore-path "$work/gitleaks-ignore" "$payload" >"$work/gitleaks.log" 2>&1; then
    echo "Gitleaks did not approve the staged source. Review the findings locally before packaging." >&2
    exit 65
fi

(cd "$payload" && zip -q -X -r "$work/Kontur-source.zip" .)
unzip -tq "$work/Kontur-source.zip"
ln "$work/Kontur-source.zip" "$output"
printf 'Packaged %s\n' "$output"
