#!/bin/zsh
set -euo pipefail
PROJECT_DIR="${0:A:h:h}"
cd "$PROJECT_DIR"
export SDKROOT="${PHOTO_EDITOR_TEST_SDK_PATH:-$(xcrun --sdk macosx --show-sdk-path)}"
export CLANG_MODULE_CACHE_PATH="$PROJECT_DIR/.build/ModuleCache"
DEVELOPER_DIR_PATH="$(xcode-select -p)"
FRAMEWORK_ARGUMENTS=()
for directory in \
    "$DEVELOPER_DIR_PATH/Library/Developer/Frameworks" \
    "$DEVELOPER_DIR_PATH/Platforms/MacOSX.platform/Developer/Library/Frameworks" \
    "$DEVELOPER_DIR_PATH/Library/Frameworks"; do
    if [[ -d "$directory/Testing.framework" ]]; then
        FRAMEWORK_ARGUMENTS=(-Xswiftc -F -Xswiftc "$directory" -Xlinker -F -Xlinker "$directory" -Xlinker -rpath -Xlinker "$directory")
        if [[ -f "${directory:h}/usr/lib/lib_TestingInterop.dylib" ]]; then
            FRAMEWORK_ARGUMENTS+=(-Xlinker -rpath -Xlinker "${directory:h}/usr/lib")
        fi
        break
    fi
done
plugins="$DEVELOPER_DIR_PATH/usr/lib/swift/host/plugins/testing"
if [[ -d "$plugins" ]]; then
    FRAMEWORK_ARGUMENTS+=(-Xswiftc -plugin-path -Xswiftc "$plugins")
fi
# The test framework requires macOS 14; the release app still targets macOS 13.
swift test --disable-sandbox --disable-xctest --enable-swift-testing \
    --sdk "$SDKROOT" --triple "$(uname -m)-apple-macosx14.0" "${FRAMEWORK_ARGUMENTS[@]}"
