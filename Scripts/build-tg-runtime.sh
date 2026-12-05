#!/bin/bash
set -euo pipefail
if [[ $# -ne 1 || -e "$1" || -L "$1" ]]; then
    echo 'Usage: Scripts/build-tg-runtime.sh <new payload directory>' >&2
    exit 64
fi
output="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
cd "$(dirname "$0")/.."

source Scripts/component-versions.sh
tg_version="${KONTUR_TG_VERSION:-$TG_VERSION}"
[[ "$tg_version" =~ ^v[0-9]+(\.[0-9]+)+$ ]]

python_archive='cpython-3.12.16%2B20261201-aarch64-apple-darwin-install_only_stripped.tar.gz'
python_url="https://github.com/astral-sh/python-build-standalone/releases/download/20261201/$python_archive"
python_sha256=36a3944fac60849b70a557f7b3ae6bbe71ffd8776a903b836e9517067de83f65
wheel_manifest=Vendor/tg-cryptography-51.0.1.sha256
work="$(mktemp -d /tmp/kontur-tg-build.XXXXXX)"
trap 'rm -rf "$work"' EXIT
stage="$work/TG"
mkdir -p "$stage/Resources" "$stage/Notices"

copy_verified() {
    /usr/bin/python3 Scripts/copy-verified-tg-files.py "$@"
}

download_verified() {
    local url="$1" destination="$2" digest="$3"
    curl --proto '=https' --proto-redir '=https' -fLsS --connect-timeout 15 \
        --max-time 120 --retry 2 --retry-max-time 130 "$url" -o "$destination"
    printf '%s  %s\n' "$digest" "$destination" | shasum -a 256 -c
}

# The archive reader copies only pinned regular files and never extracts paths from the archive.
if [[ -n "${KONTUR_TG_PYTHON_ROOT:-}" ]]; then
    copy_verified Vendor/tg-python-3.12.16.sha256 "$KONTUR_TG_PYTHON_ROOT" "$stage/Python"
else
    download_verified "$python_url" "$work/python.tar.gz" "$python_sha256"
    copy_verified Vendor/tg-python-3.12.16.sha256 "$work/python.tar.gz" "$stage/Python" python
fi
python="$stage/Python/bin/python3.12"
"$python" -I -S -B -c 'import ssl, sys; assert sys.version_info[:3] == (3,12,16); assert ssl.OPENSSL_VERSION.split()[1] == "3.5.10"; print(ssl.OPENSSL_VERSION)'

if [[ -n "${KONTUR_TG_WHEEL_TREE:-}" ]]; then
    wheels="$KONTUR_TG_WHEEL_TREE"
else
    wheels="$work/wheels"
    # Resolve for the shipped ABI without asking uv to inspect the stripped runtime.
    UV_CACHE_DIR="$work/cache" uv --no-config pip install --python /usr/bin/python3 \
        --python-version 3.12 --python-platform aarch64-apple-darwin --target "$wheels" \
        --default-index https://pypi.org/simple --no-deps --only-binary :all: --require-hashes \
        -r Scripts/tg-requirements.txt
fi
copy_verified Vendor/tg-wheel-content.sha256 "$wheels" "$stage/Modules"
if [[ -n "${KONTUR_TG_WHEEL_TREE:-}" && ! -f "$wheels/cryptography-51.0.1.dist-info/METADATA" ]]; then
    # The release cache supplies only the unchanged wheels.
    wheel_name=cryptography-51.0.1-cp311-abi3-macosx_11_0_arm64.whl
    wheel_url="https://files.pythonhosted.org/packages/49/7f/8e4e67c45d820ac683a7c99e0542f2f2a30cc7431f1233bda41669edbd29/$wheel_name"
    wheel_sha256="$(sed -n 's/^cryptography==51\.0\.1 --hash=sha256://p' Scripts/tg-requirements.txt)"
    [[ "$wheel_sha256" =~ ^[0-9a-f]{64}$ ]]
    download_verified "$wheel_url" "$work/$wheel_name" "$wheel_sha256"
    copy_verified "$wheel_manifest" "$work/$wheel_name" "$stage/Modules" --wheel
else
    copy_verified "$wheel_manifest" "$wheels" "$stage/Modules"
fi
"$python" -I -S -B -c 'import sys; sys.path.insert(0, sys.argv[1]); from cryptography.hazmat.backends.openssl.backend import backend; version = backend.openssl_version_text(); assert version.split()[1] == "4.1.1", version; print(version)' "$stage/Modules"
copy_verified Vendor/tg-ws-proxy-$tg_version.sha256 Vendor/tg-ws-proxy-$tg_version "$stage/Modules"
patch -d "$stage/Modules" -p1 < Scripts/tg-security.patch
mv "$stage/Modules/LICENSE" "$stage/Notices/Flowseal-TG-WS-Proxy.txt"
copy_verified Vendor/tg-http2.sha256 Vendor/tg-http2 "$stage/Modules"
for package in h2 hpack hyperframe; do
    mv "$stage/Modules/$package/LICENSE" "$stage/Notices/$package.txt"
done
cp Vendor/tg-runtime-notices/*.txt "$stage/Notices/"
cp "$stage/Python/lib/python3.12/LICENSE.txt" "$stage/Notices/CPython.txt"
cp Scripts/tg-bootstrap.py "$stage/Resources/bootstrap.py"
cp Scripts/tg-probe.py "$stage/Resources/probe.py"
help_out="$("$python" -I -S -B "$stage/Resources/bootstrap.py" "$stage" --help 2>&1)"
grep -q MTProto <<< "$help_out"
mv "$stage" "$output"
