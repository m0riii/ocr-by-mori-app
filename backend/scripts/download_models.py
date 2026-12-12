"""Download the Ketab OCR ONNX models into ketab_models/ (build-time step).

Layout mirrors the Hugging Face Hub repo (iw4p/ketab-ocr) so the app can
load them with load_models(model_dir=...) — no download at first launch.
Run:  python scripts/download_models.py [--out ketab_models]
"""

from __future__ import annotations

import argparse
from pathlib import Path

FILES = (
    "models/v10.onnx",
    "book/lines.onnx",
    "book/layout.onnx",
    "book/couplets.onnx",
    "book/english.onnx",
    "book/tables.onnx",  # 1.6.0 table model (optional in the engine, but shipped)
)
REPO = "iw4p/ketab-ocr"


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default="ketab_models")
    args = parser.parse_args()
    out = Path(args.out)
    from huggingface_hub import hf_hub_download

    total = 0
    for name in FILES:
        path = hf_hub_download(REPO, name, local_dir=str(out))
        size = Path(path).stat().st_size
        total += size
        print(f"{name}: {size / 1024 / 1024:.1f} MB")
    print(f"total: {total / 1024 / 1024:.1f} MB -> {out}")


if __name__ == "__main__":
    main()
