#!/bin/bash
# Builds and exercises the actual bundle without registering it with Core Audio.
set -euo pipefail
cd "$(dirname "$0")"
case "${1:-}" in
    ""|--test-only) ;;
    *) echo "Usage: $0 [--test-only]" >&2; exit 2 ;;
esac
work=$(mktemp -d "${TMPDIR:-/tmp}/voxloom-driver.XXXXXXXX")
trap 'rm -r "$work"' EXIT
bundle="$work/root/VoxLoomCable.driver"
flags=(-std=c11 -O2 -mmacosx-version-min=14.0 -Wall -Wextra -Werror -Wno-unused-parameter -framework CoreFoundation)
mkdir -p "$bundle/Contents/MacOS"
plutil -lint Info.plist
cp Info.plist "$bundle/Contents/Info.plist"
xcrun clang "${flags[@]}" -arch arm64 -arch x86_64 -fvisibility=hidden -bundle VoxLoomCable.c \
    -o "$bundle/Contents/MacOS/VoxLoomCable"
codesign --force --sign "${DRIVER_SIGN_IDENTITY:--}" --options runtime "$bundle"
codesign --verify --strict --verbose "$bundle"
xcrun clang "${flags[@]}" TestCable.c -o "$work/test"
"$work/test" "$bundle"
if [[ "${1:-}" = --test-only ]]; then exit 0; fi

# HAL bundles must stay in the global plug-in directory, never follow a
# matching CFBundleIdentifier into the user's home directory on upgrade.
cat > "$work/component.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><array><dict>
<key>RootRelativeBundlePath</key><string>VoxLoomCable.driver</string>
<key>BundleIsRelocatable</key><false/>
<key>BundleIsVersionChecked</key><true/>
<key>BundleHasStrictIdentifier</key><true/>
<key>BundleOverwriteAction</key><string>upgrade</string>
</dict></array></plist>
PLIST
pkg_opts=(--root "$work/root" --component-plist "$work/component.plist"
          --identifier io.github.lanlan-blue.voxloom.driver
          --version "$(plutil -extract CFBundleShortVersionString raw Info.plist)"
          --install-location /Library/Audio/Plug-Ins/HAL --ownership recommended)
if [[ -n "${INSTALLER_SIGN_IDENTITY:-}" ]]; then
    pkg_opts+=(--sign "$INSTALLER_SIGN_IDENTITY")
fi
mkdir -p ../dist
pkgbuild "${pkg_opts[@]}" ../dist/VoxLoomCable.pkg
