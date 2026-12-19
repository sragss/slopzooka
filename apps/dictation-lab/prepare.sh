#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
fetch() {
    local path=".build/$1" digest="$2" url="$3"
    if ! echo "$digest  $path" | shasum -a 256 -c - >/dev/null 2>&1; then
        curl --fail --location --retry 3 "$url" -o "$path.part"
        echo "$digest  $path.part" | shasum -a 256 -c -
        mv "$path.part" "$path"
    fi
}
fetch w.zip af74fed13ea7f2d5ca2a39d9f58ec177713fafd7cab63aef4e27b79f3ceca80b \
    https://github.com/ggml-org/whisper.cpp/releases/download/v1.9.2/whisper-v1.9.2-xcframework.zip
fetch model.bin bfdff4894dcb76bbf647d56263ea2a96645423f1669176f4844a1bf8e478ad30 \
    'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.en-q5_1.bin?download=true'
fetch parakeet.bin 8b205b8b39c6535e153de6fb11c51db46125d45c4f16ba496fe41a0fe71b885e \
    'https://huggingface.co/ggml-org/parakeet-GGUF/resolve/main/ggml-parakeet-tdt-0.6b-v3-q4_k.bin?download=true'
unzip -qo .build/w.zip -d .build
USER="$(id -un)" xcodegen generate
