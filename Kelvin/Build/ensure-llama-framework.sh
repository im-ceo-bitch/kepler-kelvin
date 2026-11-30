#!/bin/bash
# Xcode app-target phase, after linking and before the application's CodeSign.
# SPM owns dependency resolution and platform selection. Do not download anything here.
set -euo pipefail
fail() { echo "error: Kelvin runtime packaging: $*" >&2; exit 1; }

verify_layout() {
    local executable="$1" framework="$2" arch app_archs framework_archs
    [[ -f "$executable" ]] || fail "App executable missing: $executable"
    [[ -f "$framework/llama" && -f "$framework/Info.plist" ]] || fail "Embedded llama.framework is incomplete: $framework"
    /usr/bin/xcrun otool -L "$executable" | /usr/bin/awk '$1 == "@rpath/llama.framework/llama" {found=1} END {exit !found}' || fail "Expected linked llama runtime not found"
    /usr/bin/xcrun otool -l "$executable" | /usr/bin/awk '$1=="cmd" {r=($2=="LC_RPATH")} r && $1=="path" && $2=="@executable_path/Frameworks" {found=1} END {exit !found}' || fail "Missing LC_RPATH @executable_path/Frameworks"
    /usr/bin/xcrun otool -D "$framework/llama" | /usr/bin/awk '$1=="@rpath/llama.framework/llama" {found=1} END {exit !found}' || fail "Unexpected llama install name"
    app_archs=$(/usr/bin/xcrun lipo "$executable" -archs) || fail "Cannot read app architectures"
    framework_archs=$(/usr/bin/xcrun lipo "$framework/llama" -archs) || fail "Cannot read llama framework architectures"
    [[ -n "${app_archs//[[:space:]]/}" && -n "${framework_archs//[[:space:]]/}" ]] || fail "Empty Mach-O architecture list"
    # Normalize whitespace and compare whole architecture names (arm64 != arm64e).
    app_archs=$(printf '%s' "$app_archs" | /usr/bin/tr '\n\r\t' '   ')
    framework_archs=$(printf '%s' "$framework_archs" | /usr/bin/tr '\n\r\t' '   ')
    local -a required_archs
    read -r -a required_archs <<< "$app_archs"
    for arch in "${required_archs[@]}"; do
        [[ " $framework_archs " == *" $arch "* ]] || fail "llama framework missing architecture $arch"
    done
}

# Independent check for the signed archive, callable by either TestFlight workflow.
if [[ "${1:-}" == "--verify-app" ]]; then
    [[ "$#" == 2 ]] || fail "Usage: $0 --verify-app /path/Kelvin.app"
    app="$2"
    verify_layout "$app/Kelvin" "$app/Frameworks/llama.framework"
    /usr/bin/codesign --verify --strict "$app/Frameworks/llama.framework"
    /usr/bin/codesign --verify --deep --strict "$app"
    echo "Kelvin signed app runtime verified"
    exit 0
fi
[[ "$#" == 0 ]] || fail "Unknown arguments"
case "${PLATFORM_NAME:-}" in
    iphoneos|iphonesimulator) ;;
    *) fail "Unexpected platform: ${PLATFORM_NAME:-unset}" ;;
esac
: "${BUILT_PRODUCTS_DIR:?}" "${TARGET_BUILD_DIR:?}" "${EXECUTABLE_PATH:?}" "${FRAMEWORKS_FOLDER_PATH:?}"
source_framework="$BUILT_PRODUCTS_DIR/llama.framework"
framework="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH/llama.framework"
executable="$TARGET_BUILD_DIR/$EXECUTABLE_PATH"
[[ -f "$source_framework/llama" && -f "$source_framework/Info.plist" ]] || fail "SPM did not produce the selected llama framework: $source_framework"
[[ -f "$executable" ]] || fail "Link step did not produce $executable"
# Fail before copying or signing if the linker has regressed.
verify_layout "$executable" "$source_framework"

# Xcode may already embed a transitive SPM binary. Do not create a second
# copy phase (which can conflict with Xcode's generated copy command).
# Fill in the standard bundle location only when missing, before app signing.
if [[ ! -e "$framework" ]]; then
    /bin/mkdir -p "$(/usr/bin/dirname "$framework")"
    /usr/bin/ditto "$source_framework" "$framework"
fi
[[ ! -L "$framework" && ! -L "$framework/llama" ]] || fail "Unexpected symlink in iOS runtime bundle"
verify_layout "$executable" "$framework"
# Strip development-only files in a flat iOS framework; preserve resources.
/bin/rm -rf "$framework/Headers" "$framework/PrivateHeaders" "$framework/Modules"
if [[ "${CODE_SIGNING_ALLOWED:-YES}" == YES ]]; then
    identity="${EXPANDED_CODE_SIGN_IDENTITY:-}"
    if [[ -z "$identity" && "${PLATFORM_NAME}" == iphonesimulator ]]; then identity=-; fi
    [[ -n "$identity" ]] || fail "No resolved signing identity for embedded runtime"
    /usr/bin/codesign --force --sign "$identity" --timestamp=none "$framework"
    /usr/bin/codesign --verify --strict "$framework"
fi
verify_layout "$executable" "$framework"
echo "Kelvin embedded llama runtime verified: $framework"
