"""Engine-update test with a local stub server (no real network).

Serves a fake PyPI response (ketab-ocr 1.8.0), a fake HF model
listing (reader v11) and tiny fake .onnx files, then drives the real
backend protocol: engine_info -> check_engine_update -> update_engine
-> engine_info, verifying models land in the user data dir, settings
record the new versions, and the honesty note about package code
shipping with the next app release is present.

Run:  python test_engine_update.py
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
FAKE_ONNX = b"FAKE-ONNX" * 4096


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
            self._send(
                json.dumps({"info": {"version": "1.8.0"}}).encode(),
                "application/json",
            )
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
    assert check["code_update_with_next_app"] is True, check
    assert "نسخهٔ بعدی برنامه" in check["text"], check["text"]
    print("check_engine_update ok:", check["text"])

    result = call("update_engine")
    assert result["model_version"] == "v11", result
    assert result["reloaded"] is True, result
    assert "نسخهٔ بعدی برنامه" in result["text"], result["text"]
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
    print("models + settings ok")

    info = call("engine_info")
    assert info["model_version"] == "v11", info
    reloaded = call("reload_models")
    assert reloaded["reloaded"] is True, reloaded
    print("reload_models ok")

    call("shutdown")
    proc.wait(timeout=10)
    server.shutdown()
    print("ENGINE UPDATE TEST PASSED")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
