#!/bin/bash
# Optional fixtures: 8+ seconds of mono 16 kHz float32 PCM, then a 256-float
# speaker embedding. With neither, use deterministic numerical test inputs.
# No mic access, speaker playback, device installation or network calls.
set -euo pipefail
if (( $# > 2 )); then
    echo "Usage: $0 [mic.f32 [speaker.emb]]" >&2
    exit 2
fi
root=$(cd "$(dirname "$0")/../.." && pwd)
package="$root/dist/VoxLoomCable.pkg"
runtime="$root/.build/ai/onnxruntime-osx-universal2-1.23.2/lib/libonnxruntime.1.23.2.dylib"
models="$root/.build/ai/onnx"
if [[ ! -f "$package" || ! -f "$runtime" || ! -f "$models/fbank.onnx" ]]; then
    echo "Run ./Scripts/prepare-ai.sh and ./Driver/build.sh first." >&2
    exit 1
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/voxloom-neural.XXXXXXXX")
trap 'rm -r "$work"' EXIT
pkgutil --expand-full "$package" "$work/tree"
driver="$work/tree/Payload/VoxLoomCable.driver"
codesign --verify --strict "$driver"
(
    cd "$work"
    src="$root/Sources"
    xcrun clang -std=c11 -O2 -Wall -Wextra -Werror -mmacosx-version-min=14.0 \
        -I "$src/AudioKitCore/CAudioBridge/include" -I "$src/VoxDSP/include" -I "$src/CVoiceAI/include" \
        -c "$root/Tests/NeuralLoopback/NeuralLoopback.c" "$src/AudioKitCore/CAudioBridge/"*.c "$src/VoxDSP/"*.c
    xcrun clang++ -std=c++17 -O2 -mmacosx-version-min=14.0 \
        -I "$src/CVoiceAI/include" "$src/CVoiceAI/VoiceEngine.cpp" ./*.o \
        -framework CoreAudio -framework CoreFoundation -framework AudioToolbox -o neural
)
"$work/neural" "$driver" "$runtime" "$models" "$work/record.wav" "$@"
