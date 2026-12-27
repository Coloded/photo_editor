#!/bin/zsh
# Prepare release assets locally. Publishing is a separate, explicit tag push.
set -euo pipefail
cd "${0:A:h:h}"
channel=${1:-manual}
[[ "$channel" == manual || "$channel" == stable ]] || { echo "Usage: $0 [manual|stable]" >&2; exit 2; }
[[ -s updates/release-notes.md ]] || { echo "Missing release notes" >&2; exit 1; }

# Build on the Mac's local volume, including when the checkout is on an external drive.
work=$(mktemp -d "${TMPDIR:-/tmp}/PhotoEditor-release.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
rsync -a --exclude='._*' --exclude='.DS_Store' Package.swift Package.resolved Resources Sources Tests scripts updates "$work/"
if [[ -f .build/workspace-state.json && -d .build/artifacts/sparkle/Sparkle/Sparkle.xcframework && -d .build/checkouts && -d .build/repositories ]]; then
    mkdir "$work/.build"
    rsync -a --exclude='._*' .build/{artifacts,checkouts,repositories,workspace-state.json} "$work/.build/"
    # SwiftPM stores the binary dependency's absolute path in this cache.
    plutil -replace object.artifacts.0.path -string "$work/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework" -o "$work/.build/state.plist" "$work/.build/workspace-state.json"
    plutil -convert json -o "$work/.build/workspace-state.json" "$work/.build/state.plist"
fi
sdk="$(xcode-select -p)/SDKs/MacOSX26.5.sdk"
if [[ -z "${PHOTO_EDITOR_SDK_PATH:-}" && -d "$sdk" ]]; then export PHOTO_EDITOR_SDK_PATH="$sdk"; fi
zsh "$work/scripts/build-app.sh" --no-install
export PHOTO_EDITOR_TEST_SDK_PATH="$(cat "$work/.build/selected-sdk.txt")"
zsh "$work/scripts/test.sh"
info="$work/dist/Photo_Editor.app/Contents/Info.plist"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info")
dmg="Releases/Photo_Editor-$version-macOS-arm64.dmg"
tag="manual-$version"
assets=("$dmg")
if [[ "$channel" == stable ]]; then
    zsh "$work/scripts/prepare-update.sh"
    tag="v$version"
    assets+=(Releases/Photo_Editor-stable.dmg updates/appcast.xml)
fi
mkdir -p Releases
for asset in "${assets[@]}"; do cp "$work/$asset" "$asset"; done
shasum -a 256 "${assets[@]}" updates/release-notes.md > updates/release.sha256
shasum -a 256 -c updates/release.sha256
echo "Готово. Тег для публикации после проверки и коммита: $tag"
