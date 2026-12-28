#!/bin/zsh

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="${SCRIPT_DIR:h}"
APP_PATH="$PROJECT_DIR/dist/Photo_Editor.app"
RELEASES_DIR="$PROJECT_DIR/Releases"
UPDATES_DIR="$PROJECT_DIR/updates"
SPARKLE_TOOLS="$PROJECT_DIR/.build/artifacts/sparkle/Sparkle/bin"
KEY_ACCOUNT="photo_editor_v2"
DOWNLOAD_PREFIX="https://github.com/Coloded/photo_editor/releases/latest/download/"

die() {
    print -u2 -- "✗ Ошибка: $1"
    [[ -z "${2:-}" ]] || print -u2 -- "  Что делать: $2"
    exit 1
}

[[ -d "$APP_PATH" ]] || die \
    "Не найдено собранное приложение dist/Photo_Editor.app." \
    "Сначала выполните ./scripts/build-app.sh --no-install"
[[ -x "$SPARKLE_TOOLS/generate_appcast" ]] || die \
    "Не найден инструмент Sparkle generate_appcast." \
    "Выполните swift package resolve и повторите сборку."
[[ -x "$SPARKLE_TOOLS/sign_update" ]] || die \
    "Не найден инструмент Sparkle sign_update." \
    "Выполните swift package resolve и повторите сборку."
[[ -f "$UPDATES_DIR/release-notes.md" ]] || die \
    "Не найден файл updates/release-notes.md." \
    "Добавьте описание новой версии на русском и английском языках."

APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PATH/Contents/Info.plist")"
VERSIONED_DMG="$RELEASES_DIR/Photo_Editor-$APP_VERSION-macOS-arm64.dmg"
STABLE_DMG="$RELEASES_DIR/Photo_Editor-stable.dmg"
APPCAST_PATH="$UPDATES_DIR/appcast.xml"

[[ -f "$VERSIONED_DMG" ]] || die \
    "Не найден DMG версии $APP_VERSION." \
    "Сначала выполните ./scripts/build-app.sh --no-install"

EXPECTED_KEY="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$APP_PATH/Contents/Info.plist")"
if ! PUBLIC_KEY="$("$SPARKLE_TOOLS/generate_keys" --account "$KEY_ACCOUNT" -p)"; then
    die "Ключ Sparkle $KEY_ACCOUNT недоступен." \
        "Проверьте доступ к связке ключей и наличие исходного ключа подписи."
fi
[[ -n "$PUBLIC_KEY" && "$PUBLIC_KEY" == "$EXPECTED_KEY" ]] || die \
    "Ключ Sparkle $KEY_ACCOUNT не совпадает с публичным ключом приложения."

mkdir "$PROJECT_DIR/.build/prepare-update.lock" 2>/dev/null || die "Другая подготовка обновления уже выполняется."
trap 'rmdir "$PROJECT_DIR/.build/prepare-update.lock" 2>/dev/null || true' EXIT
TEMP_DIR="$(mktemp -d "$PROJECT_DIR/.build/update-feed.XXXXXX")"
PUBLISH_STARTED=false
PUBLISH_DONE=false
NEW_DMG=""
NEW_FEED=""
cleanup() {
    if [[ "$PUBLISH_STARTED" == true && "$PUBLISH_DONE" != true ]]; then
        if [[ -f "$TEMP_DIR/previous.dmg" ]]; then cp "$TEMP_DIR/previous.dmg" "$STABLE_DMG"; else rm -f -- "$STABLE_DMG"; fi
        if [[ -f "$TEMP_DIR/previous.xml" ]]; then cp "$TEMP_DIR/previous.xml" "$APPCAST_PATH"; else rm -f -- "$APPCAST_PATH"; fi
    fi
    [[ -z "$NEW_DMG" ]] || rm -f -- "$NEW_DMG"
    [[ -z "$NEW_FEED" ]] || rm -f -- "$NEW_FEED"
    rmdir "$PROJECT_DIR/.build/prepare-update.lock" 2>/dev/null || true
    [[ -d "$TEMP_DIR" ]] && rm -rf -- "$TEMP_DIR"
}
trap cleanup EXIT

cp "$VERSIONED_DMG" "$TEMP_DIR/Photo_Editor-stable.dmg"
cp "$UPDATES_DIR/release-notes.md" "$TEMP_DIR/Photo_Editor-stable.md"

print -- "▶ Создание подписанной ленты обновлений для Photo_Editor $APP_VERSION"
"$SPARKLE_TOOLS/generate_appcast" \
    --account "$KEY_ACCOUNT" \
    --embed-release-notes \
    --maximum-versions 1 \
    --maximum-deltas 0 \
    --download-url-prefix "$DOWNLOAD_PREFIX" \
    --link "https://github.com/Coloded/photo_editor" \
    -o "$TEMP_DIR/appcast.xml" \
    "$TEMP_DIR"

"$SPARKLE_TOOLS/sign_update" \
    --account "$KEY_ACCOUNT" \
    --verify \
    "$TEMP_DIR/appcast.xml"

SDK_PATH="$(cat "$PROJECT_DIR/.build/selected-sdk.txt")"
env CLANG_MODULE_CACHE_PATH="$PROJECT_DIR/.build/ModuleCache" swiftc -sdk "$SDK_PATH" \
    "$PROJECT_DIR/scripts/verify-update.swift" -o "$TEMP_DIR/verify-update"
"$TEMP_DIR/verify-update" "$TEMP_DIR/appcast.xml" "$TEMP_DIR/Photo_Editor-stable.dmg" "$APP_PATH/Contents/Info.plist"
hdiutil verify "$TEMP_DIR/Photo_Editor-stable.dmg" >/dev/null
[[ ! -f "$STABLE_DMG" ]] || cp "$STABLE_DMG" "$TEMP_DIR/previous.dmg"
[[ ! -f "$APPCAST_PATH" ]] || cp "$APPCAST_PATH" "$TEMP_DIR/previous.xml"
NEW_DMG="$(mktemp "$RELEASES_DIR/.stable.XXXXXX")"
NEW_FEED="$(mktemp "$UPDATES_DIR/.appcast.XXXXXX")"
cp "$TEMP_DIR/Photo_Editor-stable.dmg" "$NEW_DMG"
cp "$TEMP_DIR/appcast.xml" "$NEW_FEED"
PUBLISH_STARTED=true
mv -f "$NEW_DMG" "$STABLE_DMG"
mv -f "$NEW_FEED" "$APPCAST_PATH"
PUBLISH_DONE=true

print -- "✓ Stable DMG: $STABLE_DMG"
print -- "✓ Подписанный appcast: $APPCAST_PATH"
print -- "✓ Версия обновления: $APP_VERSION"
