#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if (( $# > 2 )); then
    echo "Usage: Scripts/package-dmg.sh [path/to/Kontur.app] [path/to/output.dmg]" >&2
    exit 64
fi

app="${1:-dist/Kontur.app}"
codesign --verify --deep --strict "$app"
version="$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist")"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Unexpected Kontur version: $version" >&2
    exit 65
fi

output="${2:-dist/Kontur-$version.dmg}"
if [[ "$output" != *.dmg || -e "$output" || -L "$output" ]]; then
    echo "Choose a new output path ending in .dmg: $output" >&2
    exit 73
fi

mkdir -p "$(dirname "$output")"
work="$(mktemp -d "$(dirname "$output")/.kontur-dmg.XXXXXX")"
work="$(cd "$work" && pwd -P)"
mountpoint="$work/mount"
mounted=false
cleanup() {
    if $mounted; then
        hdiutil detach "$mountpoint" >/dev/null 2>&1 || hdiutil detach -force "$mountpoint" >/dev/null 2>&1 || return
    fi
    rm -rf "$work"
}
trap cleanup EXIT
payload="$work/payload"
mkdir "$payload" "$mountpoint"
ditto --norsrc --noextattr --noacl "$app" "$payload/Kontur.app"
codesign --verify --deep --strict "$payload/Kontur.app"
if LC_ALL=C grep -a -r -l -F -e "${HOME%/}/" -- "$payload/Kontur.app" >/dev/null; then
    echo 'The app contains a path to the build user’s home directory.' >&2
    exit 65
else
    scan_status=$?
    if (( scan_status != 1 )); then
        echo 'Could not check the app for local home paths.' >&2
        exit "$scan_status"
    fi
fi
ln -s /Applications "$payload/Applications"
if [[ -f "$payload/Kontur.app/Contents/Resources/AppIcon.icns" ]]; then
    cp "$payload/Kontur.app/Contents/Resources/AppIcon.icns" "$payload/.VolumeIcon.icns"
fi

hdiutil create -srcfolder "$payload" -volname "Kontur $version" -fs 'HFS+' \
    -format UDRW "$work/Kontur-hfs.dmg"
if [[ -f "$payload/.VolumeIcon.icns" ]] && command -v SetFile >/dev/null; then
    hdiutil attach "$work/Kontur-hfs.dmg" -nobrowse -mountpoint "$mountpoint" >/dev/null
    mounted=true
    SetFile -a C "$mountpoint"
    hdiutil detach "$mountpoint" >/dev/null
    mounted=false
fi
hdiutil convert "$work/Kontur-hfs.dmg" -format ULMO -o "$work/Kontur.dmg"
hdiutil verify "$work/Kontur.dmg"
hdiutil attach "$work/Kontur.dmg" -nobrowse -readonly -mountpoint "$mountpoint" >/dev/null
mounted=true
codesign --verify --deep --strict "$mountpoint/Kontur.app"
[[ "$(readlink "$mountpoint/Applications")" == /Applications ]]
hdiutil detach "$mountpoint" >/dev/null
mounted=false
ln "$work/Kontur.dmg" "$output"
printf 'Packaged %s\n' "$output"
