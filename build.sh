#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
umask 022
build="${BUILD_DIR:-$PWD/.build}"
mkdir -p "$build/cache"
build="$(cd "$build" && pwd -P)"
export CLANG_MODULE_CACHE_PATH="$build/cache"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
channel="$(/usr/libexec/PlistBuddy -c 'Print :FlowGuardChannel' Info.plist)"
[[ "$channel" == stable || "$channel" =~ ^rc\.[1-9][0-9]*$ ]]
release="$version"
if [[ "$channel" != stable ]]; then release="$version-$channel"; fi
bundle="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' Info.plist)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$bundle" == org.flowguard.preview220 ]]
if [[ -n "${RELEASE_TAG:-}" && "$RELEASE_TAG" != "v$release" ]]; then
    echo "标签与 Info.plist 版本不一致" >&2
    exit 1
fi
common=(-swift-version 5 -module-cache-path "$build/cache" -import-objc-header Sources/Process.h)
mode="${1:-build}"
case "$mode" in
  test|preview)
    files=()
    for src in Sources/*.swift; do
      if [[ "$src" != "Sources/Main.swift" ]]; then files+=("$src"); fi
    done
    if [[ "$mode" == test ]]; then files+=(Tests/*.swift); else files+=(UITests/*.swift); fi
    swiftc "${common[@]}" -whole-module-optimization -target "$(uname -m)-apple-macosx15.0" "${files[@]}" -o "$build/$mode"
    isolated="$(mktemp -d "$build/isolated.XXXXXXXX")"
    mkdir -p "$isolated/Library/Application Support" "$build/previews"
    HOME="$isolated" CFFIXED_USER_HOME="$isolated" "$build/$mode" "$isolated" "$build/previews"
    exit 0 ;;
  build|package|test-quit) ;;
  *) echo "Usage: ./build.sh [test|test-quit|preview|build|package]" >&2; exit 2 ;;
esac

# A fresh staging directory prevents files from an earlier build entering a release.
stage="$(mktemp -d "$build/stage.XXXXXXXX")"
app="$stage/FlowGuard $version.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
executable="$app/Contents/MacOS/FlowGuardPreview"
archs=("$(uname -m)")
if [[ "$mode" == package ]]; then archs=(arm64 x86_64); fi
parts=()
for arch in "${archs[@]}"; do
    swiftc "${common[@]}" -target "$arch-apple-macosx15.0" -O -whole-module-optimization \
        -debug-prefix-map "$PWD=." -file-prefix-map "$PWD=." Sources/*.swift -o "$stage/$arch"
    parts+=("$stage/$arch")
done
if [[ "$mode" == package ]]; then
    lipo -create "${parts[@]}" -output "$executable"
    lipo "$executable" -verify_arch arm64 x86_64
else
    cp "${parts[0]}" "$executable"
fi
swiftc -module-cache-path "$build/cache" Icon.swift -o "$stage/icon"
"$stage/icon" "$stage/AppIcon.iconset"
iconutil -c icns "$stage/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
cp Info.plist "$app/Contents/"
cp LICENSE "$app/Contents/Resources/"
xattr -cr "$app"
codesign --force --sign - --identifier "$bundle" --timestamp=none "$app"
codesign --verify --strict --deep --all-architectures "$app"
codesign -dv --verbose=4 "$app" 2>&1 | grep -Fx 'Signature=adhoc'
echo "$app"
if [[ "$mode" == test-quit ]]; then
    swiftc -swift-version 5 -parse-as-library -module-cache-path "$build/cache" \
        scripts/TestQuit.swift -o "$stage/test-quit"
    "$stage/test-quit"
    exit 0
fi
if [[ "$mode" != package ]]; then exit 0; fi
out="${DIST_DIR:-$PWD/dist}"
mkdir -p "$out"
out="$(cd "$out" && pwd -P)"
base="FlowGuard-$release-universal"
source="FlowGuard-$release-source.zip"
ditto -c -k --norsrc --keepParent "$app" "$stage/$base.zip"
mkdir "$stage/image"
ditto --norsrc "$app" "$stage/image/FlowGuard $version.app"
ln -s /Applications "$stage/image/Applications"
hdiutil create -quiet -fs HFS+ -format UDZO -volname "FlowGuard $release" \
    -srcfolder "$stage/image" "$stage/$base.dmg"
hdiutil verify -quiet "$stage/$base.dmg"
ditto -x -k "$stage/$base.zip" "$stage/extracted"
codesign --verify --strict --deep --all-architectures "$stage/extracted/FlowGuard $version.app"
python3 -B scripts/release.py "$stage"
(
    cd "$stage"
    assets=("$base.zip" "$base.dmg" "$source" BUILD.json RELEASE.md)
    shasum -a 256 "${assets[@]}" > SHA256SUMS
    cp "${assets[@]}" SHA256SUMS "$out/"
    cd "$out"
    shasum -a 256 -c SHA256SUMS
)
