#!/bin/bash
# Assemble a native universal app without Xcode, admin privileges or installation.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p dist
work=$(mktemp -d "$PWD/dist/.package.XXXXXXXX")
trap 'rm -r "$work"' EXIT
app="$work/VoxLoom.app"
resources="$app/Contents/Resources"
binary="$app/Contents/MacOS/VoxLoom"
mkdir -p "$app/Contents/MacOS" "$resources/zh-Hans.lproj" "$resources/en.lproj"
./Scripts/prepare-ai.sh --bundle "$app/Contents"

# Separate native SwiftPM builds also work with just Command Line Tools.
slices=()
for arch in arm64 x86_64; do
    flags=(-c release --arch "$arch" --product VoxLoom --scratch-path .build/packaging)
    swift build "${flags[@]}" -debug-info-format none
    slices+=("$(swift build "${flags[@]}" --show-bin-path)/VoxLoom")
done
xcrun lipo -create "${slices[@]}" -output "$binary"
xcrun lipo "$binary" -verify_arch arm64 x86_64
xcrun strip -S -x "$binary"

# Exercise the packaged virtual device before embedding its installer.
./Driver/build.sh
./Tests/Loopback/run.sh
cp dist/VoxLoomCable.pkg Assets/Portraits.png Assets/Toons.png Assets/Actors.png LICENSE "$resources/"
cp Assets/Info.plist "$app/Contents/Info.plist"
for language in zh-Hans en; do
    strings="$resources/$language.lproj/InfoPlist.strings"
    if [[ "$language" = zh-Hans ]]; then
        reason=$(plutil -extract NSMicrophoneUsageDescription raw Assets/Info.plist)
    else
        reason="VoxLoom uses the microphone to change your voice locally in real time. You can monitor with headphones, record, or send the result to a call via a virtual audio device."
    fi
    printf '"NSMicrophoneUsageDescription" = "%s";\n' "$reason" > "$strings"
    plutil -lint "$strings"
done
plutil -lint "$app/Contents/Info.plist"
xcrun swift Scripts/Icon.swift Assets/Portraits.png "$work/VoxLoom.iconset"
iconutil -c icns "$work/VoxLoom.iconset" -o "$resources/VoxLoom.icns"

codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --all-architectures --verbose "$app"
ditto -c -k --norsrc --keepParent "$app" "$work/VoxLoom-macOS.zip"
ditto -x -k "$work/VoxLoom-macOS.zip" "$work/unpacked"
codesign --verify --strict --all-architectures "$work/unpacked/VoxLoom.app"
codesign --verify --strict --all-architectures "$work/unpacked/VoxLoom.app/Contents/Frameworks/libonnxruntime.dylib"

# Swap in the verified build only after every step has succeeded.
if [[ -e dist/VoxLoom.app ]]; then mv dist/VoxLoom.app "$work/old.app"; fi
mv "$app" dist/VoxLoom.app
mv "$work/VoxLoom-macOS.zip" dist/VoxLoom-macOS.zip
(cd dist && shasum -a 256 VoxLoom-macOS.zip VoxLoomCable.pkg > SHA256SUMS.txt)
echo "Built dist/VoxLoom.app and dist/VoxLoom-macOS.zip"
