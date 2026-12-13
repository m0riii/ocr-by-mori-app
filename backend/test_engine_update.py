"""Full engine-update test with a local stub server (no real network).

Serves a fake PyPI response (ketab-ocr 1.8.0 + a fake pure-python
wheel with sha256), a fake HF model listing (reader v11) and tiny
fake .onnx files, then drives the real backend protocol:
engine_info -> check -> update (code + models) -> check again (no
loop) -> backend restart -> downloaded code active (1.8.0).

Run:  python test_engine_update.py
"""

from __future__ import annotations

import hashlib
import io
import json
import os
import subprocess
import sys
import tempfile
import threading
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
FAKE_ONNX = b"FAKE-ONNX" * 4096


def _fake_wheel() -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as zf:
        zf.writestr("ketab_ocr/__init__.py", '__version__ = "1.8.0"\n')
        zf.writestr(
            "ketab_ocr/book/__init__.py",
            "def load_models(model_dir=None, version=None):\n    return object()\n"
            "def convert(*a, **k):\n    raise NotImplementedError\n",
        )
        zf.writestr(
            "ketab_ocr-1.8.0.dist-info/METADATA",
            "Metadata-Version: 2.1\nName: ketab-ocr\nVersion: 1.8.0\n",
        )
    return buf.getvalue()


FAKE_WHEEL = _fake_wheel()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_args):  # quiet
        pass

    def _send(self, body: bytes, content_type: str) -> None:
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):  # noqa: N802
        if self.path == "/pypi":
            port = self.server.server_address[1]
            self._send(
                json.dumps(
                    {
                        "info": {
                            "version": "1.8.0",
                            "requires_dist": ["onnxruntime", "numpy>=1.24"],
                        },
                        "urls": [
                            {
                                "packagetype": "bdist_wheel",
                                "filename": "ketab_ocr-1.8.0-py3-none-any.whl",
                                "url": f"http://127.0.0.1:{port}/wheel",
                                "digests": {
                                    "sha256": hashlib.sha256(FAKE_WHEEL).hexdigest()
                                },
                            }
                        ],
                    }
                ).encode(),
                "application/json",
            )
        elif self.path == "/wheel":
            self._send(FAKE_WHEEL, "application/octet-stream")
        elif self.path == "/hf-api":
            siblings = [
                {"rfilename": "models/v10.onnx"},
                {"rfilename": "models/v11.onnx"},
                {"rfilename": "book/lines.onnx"},
                {"rfilename": "README.md"},
            ]
            self._send(
                json.dumps({"siblings": siblings}).encode(),
                "application/json",
            )
        elif self.path.startswith("/hf/") and self.path.endswith(".onnx"):
            self._send(FAKE_ONNX, "application/octet-stream")
        else:
            self.send_response(404)
            self.end_headers()


def main() -> int:
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()
    tmp = tempfile.mkdtemp(prefix="ocr-by-mori-engine-test-")
    env = dict(
        os.environ,
        OCR_BY_MORI_DATA_DIR=tmp,
        OCR_ENGINE_PYPI_URL=f"http://127.0.0.1:{port}/pypi",
        OCR_ENGINE_HF_API_URL=f"http://127.0.0.1:{port}/hf-api",
        OCR_ENGINE_HF_BASE=f"http://127.0.0.1:{port}/hf",
    )
    proc = subprocess.Popen(
        [sys.executable, str(HERE / "backend_main.py")],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        env=env,
    )
    assert proc.stdin and proc.stdout
    next_id = 0
    events: list[dict] = []

    def call(cmd: str, params: dict | None = None) -> dict:
        nonlocal next_id
        next_id += 1
        rid = next_id
        proc.stdin.write(
            json.dumps({"id": rid, "cmd": cmd, "params": params or {}}) + "\n"
        )
        proc.stdin.flush()
        while True:
            line = proc.stdout.readline()
            if not line:
                raise RuntimeError(f"backend closed stdout during {cmd}")
            msg = json.loads(line)
            if "event" in msg:
                events.append(msg)
                continue
            assert msg.get("id") == rid, msg
            assert msg.get("ok"), f"{cmd} failed: {msg}"
            return msg["result"]

    info = call("engine_info")
    assert info["model_version"] == "v10", info
    assert info["bundled_engine_version"] == "1.7.0", info
    print("engine_info ok:", info["engine_version"], info["model_version"])

    check = call("check_engine_update")
    assert check["update_available"] is True, check
    assert check["reader_latest"] == "v11", check
    assert check["package_latest"] == "1.8.0", check
    assert check["code_update_with_next_app"] is False, check
    assert "نسخهٔ بعدی برنامه" not in check["text"], check["text"]
    print("check_engine_update ok:", check["text"])

    result = call("update_engine")
    assert result["model_version"] == "v11", result
    assert result["reloaded"] is True, result
    assert result["code_installed"] == "1.8.0", result
    assert result["restart_required"] is True, result
    assert "راه‌اندازی" in result["text"], result["text"]
    progress = [e for e in events if e["event"] == "engine_update_progress"]
    assert progress, "no progress events"
    print("update_engine ok:", result["text"], f"({len(progress)} progress events)")

    models = Path(tmp) / "ketab_models"
    assert (models / "models" / "v11.onnx").read_bytes() == FAKE_ONNX
    for name in ("lines", "layout", "couplets", "english", "tables"):
        assert (models / "book" / f"{name}.onnx").exists(), name
    settings = json.loads((Path(tmp) / "settings.json").read_text("utf-8"))
    assert settings["model_version_installed"] == "v11", settings
    assert settings["engine_version_installed"] == "1.8.0", settings
    assert settings["engine_code_version"] == "1.8.0", settings
    assert (Path(tmp) / "engine" / "1.8.0" / "ketab_ocr" / "book" / "__init__.py").exists()
    print("models + code + settings ok")

    # No loop: checking again offers nothing, only the restart note.
    check2 = call("check_engine_update")
    assert check2["update_available"] is False, check2
    assert check2["restart_required"] is True, check2
    print("no-loop check ok:", check2["text"])

    info = call("engine_info")
    assert info["model_version"] == "v11", info
    reloaded = call("reload_models")
    assert reloaded["reloaded"] is True, reloaded
    print("reload_models ok")

    call("shutdown")
    proc.wait(timeout=10)

    # Restart: downloaded code must become the active engine.
    proc2 = subprocess.Popen(
        [sys.executable, str(HERE / "backend_main.py")],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        env=env,
    )
    assert proc2.stdin and proc2.stdout
    proc2.stdin.write(json.dumps({"id": 1, "cmd": "engine_info", "params": {}}) + "\n")
    proc2.stdin.flush()
    while True:
        msg = json.loads(proc2.stdout.readline())
        if "event" in msg:
            continue
        break
    assert msg["ok"], msg
    assert msg["result"]["active_engine_version"] == "1.8.0", msg
    assert msg["result"]["restart_required"] is False, msg
    print("restart activation ok:", msg["result"]["active_engine_version"])
    proc2.stdin.write(json.dumps({"id": 2, "cmd": "shutdown", "params": {}}) + "\n")
    proc2.stdin.flush()
    proc2.wait(timeout=10)
    server.shutdown()
    print("ENGINE UPDATE TEST PASSED")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
