#!/bin/bash
# Prepare pinned Mac binaries and models. Pass --bundle with a fresh app's
# Contents directory to stage the release files. No Python or Homebrew needed.
set -euo pipefail
cd "$(dirname "$0")/.."
cache=.build/ai
mkdir -p "$cache/onnx"
work=$(mktemp -d "$cache/.prepare.XXXXXXXX")
trap 'rm -r "$work"' EXIT

contents=
if [[ $# -gt 0 ]]; then
    if [[ $# != 2 || $1 != --bundle || $2 != /*.app/Contents || ! -d $2 ]]; then
        echo "Usage: $0 [--bundle /path/to/VoxLoom.app/Contents]" >&2
        exit 2
    fi
    contents=$2
fi

sha256() {
    shasum -a 256 "$1" | cut -d' ' -f1
}

# A broken or partially downloaded file never replaces a cached asset.
fetch_verified() {
    local dest=$1 url=$2 expected=$3
    if [[ -f $dest && $(sha256 "$dest") == "$expected" ]]; then return; fi
    echo "Fetching ${dest##*/}"
    curl --fail --silent --show-error --location --retry 3 --proto '=https' \
        --connect-timeout 20 --max-time 300 --output "$work/download" "$url"
    if [[ $(sha256 "$work/download") != "$expected" ]]; then
        echo "SHA-256 mismatch for $url" >&2
        exit 1
    fi
    mv -f "$work/download" "$dest"
}

# Microsoft ONNX Runtime 1.23.2, with both CPU architectures.
ort=onnxruntime-osx-universal2-1.23.2
lib="$ort/lib/libonnxruntime.1.23.2.dylib"
fetch_verified "$cache/ort123.tgz" \
    "https://github.com/microsoft/onnxruntime/releases/download/v1.23.2/$ort.tgz" \
    49ae8e3a66ccb18d98ad3fe7f5906b6d7887df8a5edd40f49eb2b14e20885809
tar -xzf "$cache/ort123.tgz" -C "$work" "./$lib"
xcrun lipo "$work/$lib" -verify_arch arm64 x86_64
mkdir -p "$cache/$ort/lib"
if ! cmp -s "$work/$lib" "$cache/$lib"; then mv -f "$work/$lib" "$cache/$lib"; fi

# Allowlist from manifest.json at this specific revision. The same developer
# cache can also hold the separate speaker encoder and local voice samples.
revision=2db97430c6e315a819daa30e255e14615205a3d1
base="https://huggingface.co/kiarina/MeanVC2-ONNX/resolve/$revision"
graphs=()
while read -r digest name; do
    fetch_verified "$cache/onnx/$name" "$base/$name" "$digest"
    graphs+=("$cache/onnx/$name")
done <<'MODELS'
ecbe193170abe98a8c0ba9299e8fe21b418145aca924e351c667b9257c3e28c8 fbank.onnx
553869e3159af4497582072e66f09c16032a3b98ac2bad5c195b7443627616be asr.int8.onnx
f03ff1e9da3c373445f7518fa36fc99980fe4326447235fa89ea1923f57ee224 gtm.onnx
52ac682ed1790b196333d1dbf99fa2806b6c52076c85e438c9dede968572675a dit.int8.onnx
a0dbd4c83708f6e787ceebf1c1b0833398dbdea6af770887d27b19119bba2e16 vocos.int8.onnx
MODELS
# Short-chunk checkpoints exported from ASLP-lab's 40+40 weights.
# Pin a separate public Git tree so source checkouts need no LFS client.
revision=cd3ce11a9afcd0ece40deb1d683fba020bf38702
base="https://raw.githubusercontent.com/lanlan-blue/voxloom/$revision"
while read -r digest name; do
    fetch_verified "$cache/onnx/$name" "$base/$name" "$digest"
    graphs+=("$cache/onnx/$name")
done <<'MODELS'
41f635cf9ecb855404dbc8764c596aabf7277d89d9a1cc7bd6e74459ca8519ce  asr80.int8.onnx
04686d37b6bc8c65b091f79561b660cdcd0f2b522fa598a30c093e83a73ffcd1  dit40.int8.onnx
a0fa842444d87fd42867ff49b1982e94b6095716ef05d719e7e042a08c1f9b17  gtm40.onnx
MODELS
echo "Verified ONNX Runtime 1.23.2 (arm64, x86_64) and ${#graphs[@]} MeanVC2 graphs"

if [[ -n $contents ]]; then
    res="$contents/Resources"
    licenses="$res/ThirdParty"
    dylib="$contents/Frameworks/libonnxruntime.dylib"
    mkdir -p "$contents/Frameworks" "$licenses/ONNXRuntime" "$licenses/MeanVC2/licenses"
    # Require fresh destinations so an old speaker graph cannot survive a rebuild.
    mkdir "$res/MeanVC2"
    cp -X "${graphs[@]}" "$res/MeanVC2/"
    cp -X NOTICE "$res/"
    cp -X ThirdParty/ONNXRuntime/{LICENSE,ThirdPartyNotices.txt} "$licenses/ONNXRuntime/"
    cp -X ThirdParty/MeanVC2/{NOTICE,HostLoop-NOTICE} "$licenses/MeanVC2/"
    cp -X ThirdParty/MeanVC2/licenses/*.txt "$licenses/MeanVC2/licenses/"
    cp -X "$cache/$lib" "$dylib"
    codesign --force --sign - --timestamp=none "$dylib"
    codesign --verify --strict --all-architectures "$dylib"
fi
