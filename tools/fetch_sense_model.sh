#!/usr/bin/env bash
# Downloads the command bar's sentence model (sentence-transformers/
# all-MiniLM-L6-v2, Apache-2.0, int8 ONNX, ~23 MB) into data/sense for
# development, and checks it against the pinned checksums: the engine runs
# whatever is there, so a changed or tampered file is refused. The engine
# finds data/sense in development (tools/dev.sh sets PEDAL_SENSE_DIR);
# tools/install_sense_model.sh installs it for production.
set -euo pipefail
dir="$(cd "$(dirname "$0")/.." && pwd)/data/sense"
base=https://huggingface.co/sentence-transformers/all-MiniLM-L6-v2/resolve/main
mkdir -p "$dir"
tmp="$(mktemp -d "$dir/.fetch.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
curl -sSfL -o "$tmp/tokenizer.json" "$base/tokenizer.json"
curl -sSfL -o "$tmp/model.onnx" "$base/onnx/model_quint8_avx2.onnx"
(cd "$tmp" && sha256sum --quiet -c - <<'SUMS'
b941bf19f1f1283680f449fa6a7336bb5600bdcd5f84d10ddc5cd72218a0fd21  model.onnx
be50c3628f2bf5bb5e3a7f17b1f74611b2561a3a27eeab05e5aa30f411572037  tokenizer.json
SUMS
) || { echo "checksum mismatch: the downloaded model is not the pinned one" >&2; exit 1; }
mv "$tmp/tokenizer.json" "$tmp/model.onnx" "$dir/"
echo "sentence model in $dir"
