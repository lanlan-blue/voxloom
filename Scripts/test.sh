#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
frameworks="$(xcode-select -p)/Library/Developer/Frameworks"
work=$(mktemp -d "${TMPDIR:-/tmp}/voxloom-tests.XXXXXXXX")
trap 'rm -r "$work"' EXIT
flags=(--disable-xctest)
if [[ -d "$frameworks/Testing.framework" ]]; then
    flags+=(-Xswiftc -F"$frameworks" -Xlinker -rpath -Xlinker "$frameworks")
fi
# Several tests use real async WAV writers, timed workers and ONNX. Avoid
# competing for the same runner cores across independent test cases.
# Concurrency exercised inside each test is unchanged.
if [[ ${GITHUB_ACTIONS:-} == true ]]; then
    flags+=(--no-parallel)
fi
if ! swift test "${flags[@]}" 2>&1 | tee "$work/swift.log"; then
    if [[ ${GITHUB_ACTIONS:-} == true ]]; then
        # Expose only failing test identifiers, never audio, paths or values.
        awk '/✘ Test [a-zA-Z_][a-zA-Z0-9_]*\(.* failed/ {
            split($3,n,"[(]"); if(n[1] ~ /^[a-zA-Z_][a-zA-Z0-9_]*$/)
                print "::error::Swift test failed: " n[1]
        }' "$work/swift.log"
    fi
    exit 1
fi
./Driver/test.sh
xcrun clang++ -std=c++17 -Wall -Wextra -Werror -O2 -ISources/CVoiceAI \
    Tests/Continuity/Continuity.cpp -o "$work/continuity"
"$work/continuity"
