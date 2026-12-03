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

python_archive='cpython-3.12.16%2B20261124-aarch64-apple-darwin-install_only_stripped.tar.gz'
python_url="https://github.com/astral-sh/python-build-standalone/releases/download/20261124/$python_archive"
work="$(mktemp -d /tmp/kontur-tg-build.XXXXXX)"
trap 'rm -rf "$work"' EXIT
stage="$work/TG"
mkdir -p "$stage/Resources" "$stage/Notices"

copy_verified() {
    /usr/bin/python3 Scripts/copy-verified-tg-files.py "$@"
}

# The archive reader copies only pinned regular files and never extracts paths from the archive.
if [[ -n "${KONTUR_TG_PYTHON_ROOT:-}" ]]; then
    copy_verified Vendor/tg-python-3.12.16.sha256 "$KONTUR_TG_PYTHON_ROOT" "$stage/Python"
else
    curl --proto '=https' --proto-redir '=https' -fL --max-time 120 "$python_url" -o "$work/python.tar.gz"
    copy_verified Vendor/tg-python-3.12.16.sha256 "$work/python.tar.gz" "$stage/Python" python
fi
python="$stage/Python/bin/python3.12"
"$python" -I -S -B -c 'import ssl, sys; assert sys.version_info[:3] == (3,12,16); assert ssl.OPENSSL_VERSION.split()[1] == "3.5.9"; print(ssl.OPENSSL_VERSION)'

if [[ -n "${KONTUR_TG_WHEEL_TREE:-}" ]]; then
    wheels="$KONTUR_TG_WHEEL_TREE"
else
    wheels="$work/wheels"
    UV_CACHE_DIR="$work/cache" uv --no-config pip install --python "$python" --target "$wheels" \
        --default-index https://pypi.org/simple --no-deps --only-binary :all: --require-hashes \
        -r Scripts/tg-requirements.txt
fi
copy_verified Vendor/tg-wheel-content.sha256 "$wheels" "$stage/Modules"
copy_verified Vendor/tg-ws-proxy-$tg_version.sha256 Vendor/tg-ws-proxy-$tg_version "$stage/Modules"
mv "$stage/Modules/LICENSE" "$stage/Notices/Flowseal-TG-WS-Proxy.txt"
copy_verified Vendor/tg-http2.sha256 Vendor/tg-http2 "$stage/Modules"
for package in h2 hpack hyperframe; do
    mv "$stage/Modules/$package/LICENSE" "$stage/Notices/$package.txt"
done
cp Vendor/tg-runtime-notices/*.txt "$stage/Notices/"
cp "$stage/Python/lib/python3.12/LICENSE.txt" "$stage/Notices/CPython.txt"
cp Scripts/tg-bootstrap.py "$stage/Resources/bootstrap.py"
cp Scripts/tg-probe.py "$stage/Resources/probe.py"
"$python" -I -S -B "$stage/Resources/bootstrap.py" "$stage" --help | grep -q MTProto
mv "$stage" "$output"
