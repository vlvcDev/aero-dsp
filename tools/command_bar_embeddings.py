#!/usr/bin/env python3
"""Sentence vectors for the command bar's tone vocabulary (dev time only).

The app matches a request it can't place to the nearest vocabulary phrase
by meaning (docs/command-bar-plan.md, layer 3). The phrases' vectors are
computed here once and shipped as a small asset; at run time only the
request is embedded.

    # 1. list the texts that need vectors (from the app's own code):
    cd apps/pedal_ui && DUMP_BAR_TEXTS=/tmp/bar-texts.json \\
        flutter test test/tone_sense_test.dart
    # 2. embed them (needs: pip install onnxruntime tokenizers numpy):
    python3 tools/command_bar_embeddings.py /tmp/bar-texts.json MODEL_DIR

MODEL_DIR holds sentence-transformers/all-MiniLM-L6-v2's tokenizer.json and
an ONNX export (onnx/model_quint8_avx2.onnx). Writes
apps/pedal_ui/assets/command_bar/examples.json (the phrases) and
apps/pedal_ui/test/fixtures/clause_vectors.json (the test requests).

Vectors are mean-pooled, unit length, stored as int8 (x127) in base64.
"""

import base64
import json
import sys
from pathlib import Path

import numpy as np
import onnxruntime as ort
from tokenizers import Tokenizer

ROOT = Path(__file__).resolve().parents[1]
MODEL = "sentence-transformers/all-MiniLM-L6-v2 (int8 ONNX)"


def embedder(model_dir: Path):
    tok = Tokenizer.from_file(str(model_dir / "tokenizer.json"))
    # One text at a time, unpadded, as the app embeds a request: the int8
    # model quantizes over the whole batch, so batching shifts the vectors.
    tok.no_padding()
    tok.enable_truncation(128)
    onnx = next(model_dir.glob("*.onnx"))
    session = ort.InferenceSession(str(onnx), providers=["CPUExecutionProvider"])
    names = {i.name for i in session.get_inputs()}

    def embed(texts):
        out = []
        for start in range(len(texts)):
            enc = tok.encode_batch(texts[start:start + 1])
            ids = np.array([e.ids for e in enc], dtype=np.int64)
            mask = np.array([e.attention_mask for e in enc], dtype=np.int64)
            feed = {"input_ids": ids, "attention_mask": mask}
            if "token_type_ids" in names:
                feed["token_type_ids"] = np.zeros_like(ids)
            hidden = session.run(None, feed)[0]
            v = (hidden * mask[..., None]).sum(1) / mask.sum(1, keepdims=True)
            out.extend(v / np.linalg.norm(v, axis=1, keepdims=True))
        return out

    return embed


def pack(texts, vectors):
    return {
        "model": MODEL,
        "dims": int(len(vectors[0])) if vectors else 0,
        "scale": 127,
        "vectors": {
            t: base64.b64encode(np.clip(np.round(v * 127), -127, 127).astype(np.int8).tobytes()).decode()
            for t, v in zip(texts, vectors)
        },
    }


def main() -> None:
    texts = json.loads(Path(sys.argv[1]).read_text())
    embed = embedder(Path(sys.argv[2]))
    for key, path in (
        ("examples", ROOT / "apps/pedal_ui/assets/command_bar/examples.json"),
        ("clauses", ROOT / "apps/pedal_ui/test/fixtures/clause_vectors.json"),
    ):
        items = sorted(set(texts[key]))
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(pack(items, embed(items)), separators=(",", ":")))
        print(f"{len(items)} vectors -> {path.relative_to(ROOT)} ({path.stat().st_size // 1024} KB)")


if __name__ == "__main__":
    main()
