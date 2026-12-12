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
sys.path.insert(0, str(HERE))


def test_keyword_search() -> None:
    """Multi-keyword search: page-level AND, '#' hashtags, and the
    file-level fallback when the words sit on different pages."""
    from ocr_by_mori.search_index import SearchIndex

    def make_index(files: dict[str, list[str]]) -> SearchIndex:
        idx = SearchIndex(Path(tempfile.mkdtemp()) / "index.db")
        for path, pages in files.items():
            fid = idx.register_file(path, size=1, mtime=1.0)
            idx.store_indexed_text(fid, pages)
        return idx

    # Both words on one page -> page-level hit; '#' form identical.
    idx = make_index({"/a.pdf": ["سند دومان پرداخت شد", "صفحهٔ دیگر"]})
    plain = idx.search("سند دومان")
    assert [(r["path"], r["page"], r["match_scope"]) for r in plain] == [
        ("/a.pdf", 1, "page")
    ], plain
    hashed = idx.search("#سند #دومان")
    assert [(r["path"], r["page"]) for r in hashed] == [("/a.pdf", 1)], hashed
    # Snippet markers wrap both words (UI highlights every marker).
    assert plain[0]["snippet"].count("\x01") >= 2, plain[0]["snippet"]

    # Words on different pages -> file-level fallback returns both
    # pages of that file, and excludes a file holding only one word.
    idx = make_index({
        "/b.pdf": ["سند بانکی صادر شد", "حساب دومان تسویه شد", "بی‌ربط"],
        "/c.pdf": ["فقط سند اینجاست"],
    })
    fb = idx.search("#سند #دومان")
    assert {(r["path"], r["page"]) for r in fb} == {
        ("/b.pdf", 1), ("/b.pdf", 2)
    }, fb
    assert all(r["match_scope"] == "file" for r in fb), fb
    assert idx.search("سند ناموجود") == []
    print("keyword search ok")


def main() -> int:
    test_keyword_search()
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
    assert ping["app_version"] == "0.8", ping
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
    assert status == {
        "done": 0, "total": 0, "paused": False, "active": False,
        "percent": 100, "current_file": "", "page": 0, "pages": 0, "stage": "",
    }, status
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
