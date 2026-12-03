#!/bin/bash
set -euo pipefail

project="$(cd -- "$(dirname -- "$0")/.." && pwd)"
output="${1:-$project/.dist}"
state="${2:-$project/.build}"
mkdir -p "$output" "$state"
output="$(cd -- "$output" && pwd)"
state="$(cd -- "$state" && pwd)"
cd "$project"

mkdir -p "$state/cache" "$state/config" "$state/security" "$state/modules" "$state/tmp"
export CLANG_MODULE_CACHE_PATH="$state/modules"
export SWIFTPM_MODULECACHE_OVERRIDE="$state/modules"
export TMPDIR="$state/tmp/"
swift_options=(--package-path "$project" --scratch-path "$state/swift"
               --cache-path "$state/cache" --config-path "$state/config"
               --security-path "$state/security" --configuration release)

swift build "${swift_options[@]}" --product HandyTranslate
bin="$(swift build "${swift_options[@]}" --show-bin-path)"
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
stage="$(mktemp -d "$state/package.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
app="$stage/volume/HandyTranslate.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$stage/HandyTranslate.iconset"
install -m 755 "$bin/HandyTranslate" "$app/Contents/MacOS/HandyTranslate"
install -m 644 Resources/Info.plist "$app/Contents/Info.plist"

for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Resources/HandyTranslate.png \
        --out "$stage/HandyTranslate.iconset/icon_${size}x${size}.png" >/dev/null
    retina="$((size * 2))"
    sips -z "$retina" "$retina" Resources/HandyTranslate.png \
        --out "$stage/HandyTranslate.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$stage/HandyTranslate.iconset" -o "$app/Contents/Resources/HandyTranslate.icns"
plutil -lint "$app/Contents/Info.plist"
# A stable signing identity keeps macOS privacy permissions across updates; without one, sign ad hoc.
if [ -n "${SIGN_IDENTITY:-}" ]; then
    sign_options=(--sign "$SIGN_IDENTITY" --timestamp=none)
    if [ -n "${SIGN_KEYCHAIN:-}" ]; then
        security unlock-keychain -p "" "$SIGN_KEYCHAIN" 2>/dev/null || true
        sign_options+=(--keychain "$SIGN_KEYCHAIN")
    fi
    codesign --force "${sign_options[@]}" "$app"
else
    codesign --force --sign - "$app"
fi
codesign --verify --strict --verbose=2 "$app"
ln -s /Applications "$stage/volume/Applications"

dmg="HandyTranslate-$version.dmg"
hdiutil create -srcfolder "$stage/volume" -volname "HandyTranslate $version" -format UDZO "$stage/$dmg"
hdiutil verify "$stage/$dmg"
mv -f -- "$stage/$dmg" "$output/$dmg"
printf '%s\n' "$output/$dmg"
