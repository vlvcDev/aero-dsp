#!/usr/bin/env bash
# Downloads the command bar's sentence model (all-MiniLM-L6-v2, Apache-2.0,
# int8 ONNX, ~23 MB) into data/sense for development; the engine finds it
# there (see crates/pedal-engine/src/sense.rs). Packages install it in
# /usr/share/pedal/sense instead.
set -euo pipefail
dir="$(cd "$(dirname "$0")/.." && pwd)/data/sense"
mkdir -p "$dir"
base=https://huggingface.co/sentence-transformers/all-MiniLM-L6-v2/resolve/main
curl -sSfL -o "$dir/tokenizer.json" "$base/tokenizer.json"
curl -sSfL -o "$dir/model.onnx" "$base/onnx/model_quint8_avx2.onnx"
echo "sentence model in $dir"
