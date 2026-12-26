#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

source Scripts/component-versions.sh
zapret_version="${KONTUR_ZAPRET_VERSION:-$ZAPRET_VERSION}"
tg_version="${KONTUR_TG_VERSION:-$TG_VERSION}"
[[ "$zapret_version" =~ ^v[0-9]+(\.[0-9]+)+$ && "$tg_version" =~ ^v[0-9]+(\.[0-9]+)+$ ]]
work="$(mktemp -d /tmp/kontur-build.XXXXXX)"
trap 'rm -rf "$work"' EXIT
if (( $# != 0 )); then
    echo "Usage: Scripts/build.sh" >&2
    exit 64
fi

# These are the files needed by the upstream macOS tpws target, from the pinned upstream tag.
(cd Vendor/zapret-$zapret_version && shasum -a 256 -c ../zapret-$zapret_version.sha256 >/dev/null)
zapret="$work/zapret"
ditto Vendor/zapret-$zapret_version "$zapret"
patch -d "$zapret" -p1 < Scripts/tpws-macos-resolver-stack.patch
make -C "$zapret/tpws" mac

result=Kontur
stage="$work/$result.app"
exe="$stage/Contents/MacOS"
res="$stage/Contents/Resources"
mkdir -p "$exe" "$res/Licenses" dist
cp Scripts/Info.plist "$stage/Contents"
if [[ -z "${KONTUR_UPDATE_PUBLIC_KEY:-}" && -f Scripts/update-public-key.txt ]]; then
    KONTUR_UPDATE_PUBLIC_KEY="$(cat Scripts/update-public-key.txt)"
fi
if [[ -n "${KONTUR_UPDATE_PUBLIC_KEY:-}" ]]; then
    [[ "$KONTUR_UPDATE_PUBLIC_KEY" =~ ^[A-Za-z0-9+/]{87}=$ ]]
    /usr/libexec/PlistBuddy -c "Add :KonturUpdatePublicKey string $KONTUR_UPDATE_PUBLIC_KEY" "$stage/Contents/Info.plist"
fi
swiftc -swift-version 6 -O -target arm64-apple-macosx13.0 -module-cache-path "$work/swift-cache" \
    Sources/KonturLogo.swift Scripts/generate-icon.swift -o "$work/generate-icon"
"$work/generate-icon" "$work/AppIcon.iconset"
/usr/bin/iconutil -c icns "$work/AppIcon.iconset" -o "$res/AppIcon.icns"
[[ -s "$res/AppIcon.icns" ]]
cp "$zapret/tpws/tpws" "$res"
cp "$zapret/docs/LICENSE.txt" "$res/Licenses/Zapret.txt"
cp Scripts/epoll-shim-LICENSE.txt "$res/Licenses/epoll-shim.txt"
cp Scripts/TG-WS-Proxy-LICENSE.txt "$res/Licenses/TG-WS-Proxy.txt"
cp LICENSE "$res/Licenses/Kontur.txt"
cp THIRD_PARTY.md "$res/Licenses/THIRD_PARTY.md"
printf '%s\n' "$zapret_version" > "$res/zapret.version"
printf '%s\n' "$tg_version" > "$res/telegram.version"
KONTUR_TG_VERSION="$tg_version" Scripts/build-tg-runtime.sh "$res/TG"
"$res/TG/Python/bin/python3.12" -I -B Scripts/test-tg-policy.py "$res/TG/Modules"
clang -Wall -Wextra -mmacosx-version-min=13.0 -arch arm64 Scripts/tg-launch.c -o "$exe/EngineRunner"
helpers="$stage/Contents/Helpers"
daemons="$stage/Contents/Library/LaunchDaemons"
mkdir -p "$helpers" "$daemons"
swiftc -swift-version 6 -O -target arm64-apple-macosx13.0 -module-cache-path "$work/swift-cache" \
    Sources/L10n.swift Sources/AppInstallation.swift Sources/UpdateFeed.swift Sources/UpdateProcess.swift \
    Scripts/update-installer.swift -o "$helpers/KonturUpdater"
/usr/bin/strip -Sx "$helpers/KonturUpdater"
codesign --force --options runtime --sign - "$helpers/KonturUpdater"
swiftc -swift-version 6 -O -target arm64-apple-macosx13.0 -module-cache-path "$work/swift-cache" \
    NetworkHelper/Protocol.swift NetworkHelper/Daemon.swift Sources/L10n.swift Sources/SystemSOCKS.swift \
    -o "$helpers/KonturNetworkDaemon"
/usr/bin/strip -Sx "$helpers/KonturNetworkDaemon"
codesign --force --options runtime --sign - "$helpers/KonturNetworkDaemon"
daemon_sha256="$(shasum -a 256 "$helpers/KonturNetworkDaemon" | awk '{print $1}')"
[[ "$daemon_sha256" =~ ^[0-9a-f]{64}$ ]]
/usr/libexec/PlistBuddy -c "Add :KonturNetworkDaemonSHA256 string $daemon_sha256" "$stage/Contents/Info.plist"
cat > "$work/EmbeddedNetworkDaemonBuild.swift" <<SWIFT
enum EmbeddedNetworkDaemon {
    static let sha256: String? = "$daemon_sha256"
}
SWIFT
swiftc -swift-version 6 -Osize -target arm64-apple-macosx13.0 -module-cache-path "$work/swift-cache" \
    -D EMBEDDED_NETWORK_DAEMON_SHA256 NetworkHelper/Protocol.swift Sources/*.swift "$work/EmbeddedNetworkDaemonBuild.swift" -o "$exe/Kontur"
swiftc -swift-version 6 -target arm64-apple-macosx13.0 -module-cache-path "$work/swift-cache" \
    NetworkHelper/Protocol.swift Sources/L10n.swift Sources/SystemSOCKS.swift Sources/EmbeddedNetworkDaemon.swift Sources/NetworkAccess.swift Sources/NetworkApproval.swift Sources/ProxySwitch.swift Scripts/test-network-approval.swift -o "$work/test-network-approval"
"$work/test-network-approval"
swiftc -swift-version 6 -target arm64-apple-macosx13.0 -module-cache-path "$work/swift-cache" -D NETWORK_TEST \
    NetworkHelper/Protocol.swift NetworkHelper/Daemon.swift Sources/L10n.swift Sources/SystemSOCKS.swift \
    Scripts/test-routing-recovery.swift -o "$work/test-routing-recovery"
"$work/test-routing-recovery"
swiftc -swift-version 6 -target arm64-apple-macosx13.0 -module-cache-path "$work/swift-cache" \
    Sources/L10n.swift Scripts/test-language.swift -o "$work/test-language"
"$work/test-language"
swiftc -swift-version 6 -target arm64-apple-macosx13.0 -module-cache-path "$work/swift-cache" \
    Sources/TelegramSecret.swift Sources/TelegramApplication.swift Scripts/test-telegram-security.swift -o "$work/test-telegram-security"
"$work/test-telegram-security"
swiftc -swift-version 6 -target arm64-apple-macosx13.0 -module-cache-path "$work/swift-cache" \
    NetworkHelper/Protocol.swift Sources/L10n.swift Sources/SystemSOCKS.swift Sources/EmbeddedNetworkDaemon.swift Sources/NetworkAccess.swift Sources/NetworkApproval.swift \
    Sources/TelegramSecret.swift Sources/TelegramApplication.swift Sources/Profiles.swift Sources/Engine.swift \
    -D AUTO_REPAIR_TEST Sources/AutoRepair.swift Scripts/test-auto-repair.swift -o "$work/test-auto-repair"
"$work/test-auto-repair"
# Keep minimal SMAppService plist so legacy SMAppService entries can still be unregistered cleanly.
python3 - "$daemons/local.kontur.network.plist" <<'PYTHON'
import plistlib
import sys
with open(sys.argv[1], "wb") as output:
    plistlib.dump({
        "Label": "local.kontur.network",
        "BundleProgram": "Contents/Helpers/KonturNetworkDaemon",
    }, output)
PYTHON
plutil -lint "$daemons/local.kontur.network.plist"
"$exe/EngineRunner" "$res/TG" --help > "$work/tg-help.txt" 2>&1
grep -q 'MTProto' "$work/tg-help.txt"
"$res/tpws" --socks --bind-addr=127.0.0.1 --port=10808 --split-pos=2 --dry-run
/usr/bin/strip -Sx "$res/tpws"
codesign --force --options runtime --sign - "$res/tpws"
find "$res/TG" -type f \( -name '*.dylib' -o -name '*.so' -o -perm -111 \) | while IFS= read -r bin; do
    if file -b "$bin" | grep -q 'Mach-O'; then
        codesign --force --sign - "$bin"
    fi
done
/usr/bin/strip -Sx "$exe/EngineRunner"
codesign --force --options runtime --sign - "$exe/EngineRunner"
/usr/bin/strip -Sx "$exe/Kontur"
codesign --force --options runtime --sign - "$stage"
codesign --verify --deep --strict "$stage"
swiftc -swift-version 6 -target arm64-apple-macosx13.0 -module-cache-path "$work/swift-cache" \
    Sources/L10n.swift Sources/AppInstallation.swift Scripts/test-app-installation.swift -o "$work/test-app-installation"
"$work/test-app-installation" "$stage"
swiftc -swift-version 6 -target arm64-apple-macosx13.0 -module-cache-path "$work/swift-cache" \
    Sources/L10n.swift Sources/UpdateFeed.swift Sources/UpdateProcess.swift Scripts/test-update-feed.swift -o "$work/test-update-feed"
"$work/test-update-feed"
python3 Scripts/smoke-proxies.py "$stage"
if [[ -e "dist/$result.app" ]]; then
    mv "dist/$result.app" "$work/old.app"
fi
mv "$stage" "dist/$result.app"
printf 'Built %s/dist/%s.app\n' "$PWD" "$result"
