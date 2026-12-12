"""Backend protocol smoke test (no OCR models needed).

Spawns backend_main.py with a temp data dir and exercises ping,
settings, folders, search on an empty index, history add/list/clear
(only submitted searches are recorded), archive list, index status.

Run:  python smoke_test.py
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent


def main() -> int:
    tmp = tempfile.mkdtemp(prefix="ocr-by-mori-smoke-")
    env = dict(os.environ, OCR_BY_MORI_DATA_DIR=tmp)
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
            json.dumps({"id": rid, "cmd": cmd, "params": params or {}},
                       ensure_ascii=False) + "\n"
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

    ping = call("ping")
    assert ping["app_version"] == "0.6", ping
    assert ping["engine_version"] == "1.7.0", ping
    assert ping["model_version"] == "v10", ping
    print("ping ok:", ping["app_version"], ping["engine_version"], ping["model_version"])

    settings = call("get_settings")
    assert settings["theme"] == "light", settings
    settings = call("set_settings", {"patch": {"theme": "dark"}})
    assert settings["theme"] == "dark", settings
    print("settings ok")

    assert call("list_folders")["folders"] == []
    status = call("index_status")
    assert status == {"done": 0, "total": 0, "paused": False, "active": False}, status
    print("index status ok")

    # Search on an empty index: no results, and a non-recorded (typing)
    # search must NOT land in history (v0.5 keystroke-fragment bug).
    assert call("search", {"query": "بانک"})["results"] == []
    assert call("history_list")["history"] == []
    # Submitted search (record=true) is saved once.
    call("search", {"query": "تنخواه", "record": True})
    history = call("history_list")["history"]
    assert [h["query"] for h in history] == ["تنخواه"], history
    call("history_add", {"query": "بانک", "result_count": 3})
    history = call("history_list")["history"]
    assert [h["query"] for h in history] == ["بانک", "تنخواه"], history
    call("history_clear")
    assert call("history_list")["history"] == []
    print("search + history ok")

    archive = call("archive_list")
    assert archive == {"files": [], "books": []}, archive
    print("archive ok")

    call("shutdown")
    proc.wait(timeout=10)
    print("SMOKE TEST PASSED")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
