#!/usr/bin/env bash
# Installs the command bar's sentence model where the engine service looks
# for it (deploy/systemd/pedal-engine.service sets PEDAL_SENSE_DIR):
#
#     sudo tools/install_sense_model.sh [DEST]     # default /usr/share/pedal/sense
#
# Fetches it into data/sense first if it isn't there (run that part as your
# own user: tools/fetch_sense_model.sh). Files are checked against the
# pinned checksums before they're installed, read-only.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
src="$repo/data/sense"
dest="${1:-/usr/share/pedal/sense}"
if [[ ! -f "$src/model.onnx" || ! -f "$src/tokenizer.json" ]]; then
  echo "no model in $src: run tools/fetch_sense_model.sh first (as your user)" >&2
  exit 1
fi
(cd "$src" && sha256sum --quiet -c - <<'SUMS'
b941bf19f1f1283680f449fa6a7336bb5600bdcd5f84d10ddc5cd72218a0fd21  model.onnx
be50c3628f2bf5bb5e3a7f17b1f74611b2561a3a27eeab05e5aa30f411572037  tokenizer.json
SUMS
) || { echo "checksum mismatch in $src: refetch it" >&2; exit 1; }
install -d -m 0755 "$dest"
install -m 0644 "$src/model.onnx" "$src/tokenizer.json" "$repo/deploy/sense/NOTICE" "$dest/"
echo "installed the sentence model in $dest"
