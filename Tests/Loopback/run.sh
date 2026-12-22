#!/bin/bash
# Test the actual release payload without installing it or touching audio devices.
set -euo pipefail
cd "$(dirname "$0")/../.."
package=dist/VoxLoomCable.pkg
if [[ ! -f "$package" ]]; then
    echo "Run ./Driver/build.sh first to produce $package" >&2
    exit 1
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/voxloom-loopback.XXXXXXXX")
trap 'rm -r "$work"' EXIT
pkgutil --expand-full "$package" "$work/tree"
driver="$work/tree/Payload/VoxLoomCable.driver"
codesign --verify --strict "$driver"

xcrun clang -std=c11 -O2 -Wall -Wextra -Werror -mmacosx-version-min=14.0 \
    -I Sources/AudioKitCore/CAudioBridge/include -I Sources/VoxDSP/include \
    Tests/Loopback/Loopback.c Sources/AudioKitCore/CAudioBridge/*.c Sources/VoxDSP/*.c \
    -framework CoreAudio -framework CoreFoundation -framework AudioToolbox -o "$work/loopback"
"$work/loopback" "$driver"
