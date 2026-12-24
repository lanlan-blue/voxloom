#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
frameworks="$(xcode-select -p)/Library/Developer/Frameworks"
if [[ -d "$frameworks/Testing.framework" ]]; then
    swift test --disable-xctest -Xswiftc -F"$frameworks" -Xlinker -rpath -Xlinker "$frameworks"
else
    swift test --disable-xctest
fi
./Driver/test.sh
work=$(mktemp -d "${TMPDIR:-/tmp}/voxloom-continuity.XXXXXXXX")
trap 'rm -r "$work"' EXIT
xcrun clang++ -std=c++17 -Wall -Wextra -Werror -O2 -ISources/CVoiceAI \
    Tests/Continuity/Continuity.cpp -o "$work/continuity"
"$work/continuity"
