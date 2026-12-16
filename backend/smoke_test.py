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


def test_page_preview() -> None:
    """Page preview: image files downscale to JPEG; PDFs render via
    pypdfium2 when available; errors come back as {"error": ...}."""
    import base64

    from backend_main import render_page_preview

    tmp = Path(tempfile.mkdtemp(prefix="ocr-by-mori-preview-"))
    assert "error" in render_page_preview(str(tmp / "nope.pdf"), 1)
    assert "error" in render_page_preview(__file__, 1)

    try:
        from PIL import Image
    except ImportError:
        print("page preview: PIL missing, image test skipped")
    else:
        img = tmp / "scan.png"
        Image.new("RGB", (1600, 2200), (240, 240, 235)).save(img)
        r = render_page_preview(str(img), 1)
        assert r["page"] == 1 and r["pages"] == 1, r
        jpeg = base64.b64decode(r["image_base64"])
        assert jpeg[:2] == b"\xff\xd8", jpeg[:8]  # JPEG magic
        with Image.open(__import__("io").BytesIO(jpeg)) as out:
            assert out.width == 1000, out.size
        print("page preview image ok")

    try:
        import pypdfium2 as pdfium
    except ImportError:
        print("page preview: pypdfium2 missing locally, PDF test skipped")
        return
    pdf_path = tmp / "doc.pdf"
    pdf = pdfium.PdfDocument.new()
    pdf.new_page(595, 842)
    pdf.new_page(595, 842)
    pdf.save(str(pdf_path))
    pdf.close()
    r = render_page_preview(str(pdf_path), 2)
    assert r["page"] == 2 and r["pages"] == 2, r
    assert base64.b64decode(r["image_base64"])[:2] == b"\xff\xd8"
    # Out-of-range page clamps instead of erroring.
    assert render_page_preview(str(pdf_path), 99)["page"] == 2
    print("page preview pdf ok")


def test_localsend() -> None:
    """LocalSend: discovery with no peers returns a list; sending to
    a fake receiver does prepare-upload + upload with progress; a
    single PDF page extracts to <stem>-page-<N>.pdf (pdfium-guarded)."""
    import threading
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    from ocr_by_mori import localsend

    devices = localsend.discover(timeout=1.0)
    assert isinstance(devices, list), devices
    print("localsend discover ok:", len(devices), "device(s)")

    received: dict = {}

    class FakeReceiver(BaseHTTPRequestHandler):
        def do_POST(self):  # noqa: N802
            length = int(self.headers.get("Content-Length") or 0)
            raw = self.rfile.read(length) if length else b""
            if self.path.startswith("/api/localsend/v2/prepare-upload"):
                req = json.loads(raw)
                received["info"] = req["info"]
                fid, meta = next(iter(req["files"].items()))
                received["meta"] = meta
                body = json.dumps(
                    {"sessionId": "s1", "files": {fid: "tok1"}}
                ).encode()
                self.send_response(200)
            elif self.path.startswith("/api/localsend/v2/upload"):
                assert "sessionId=s1" in self.path and "token=tok1" in self.path
                received["bytes"] = raw
                body = b"{}"
                self.send_response(200)
            else:
                body = b"{}"
                self.send_response(404)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *_args):
            pass

    server = ThreadingHTTPServer(("127.0.0.1", 0), FakeReceiver)
    port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()
    tmp = Path(tempfile.mkdtemp(prefix="ocr-by-mori-send-"))
    try:
        # Editable sender name: fixed once set, blank -> default.
        assert localsend.set_alias("  حسابداری   Mori ") == "حسابداری Mori"
        assert localsend.own_info()["alias"] == "حسابداری Mori"
        src = tmp / "سند.txt"
        src.write_bytes("hello localsend".encode())
        progress: list[tuple[int, int]] = []
        r = localsend.send_file(
            "127.0.0.1", port, "http", str(src),
            progress_cb=lambda s, t: progress.append((s, t)),
        )
        assert r["sent"] and r["fileName"] == "سند.txt", r
        assert received["bytes"] == b"hello localsend", received
        assert received["info"]["alias"] == "حسابداری Mori", received["info"]
        assert received["meta"]["size"] == len(b"hello localsend")
        assert progress and progress[-1][0] == progress[-1][1], progress
        print("localsend send ok")

        # Unreachable peer -> clear error code, not a hang/crash.
        try:
            localsend.send_file("127.0.0.1", 9, "http", str(src))
            raise AssertionError("expected unreachable")
        except localsend.LocalSendError as exc:
            assert exc.code == "unreachable", exc.code
        print("localsend unreachable ok")
        assert localsend.set_alias("") == "OCR by Mori"
        print("localsend alias ok")

        # Direct link: token URL serves the file once, then stops;
        # wrong token 404s; share_stop closes it immediately.
        import time
        import urllib.error
        import urllib.parse
        import urllib.request

        share = localsend.start_share(str(src))
        assert share["ip"] and share["port"] and share["fileName"] == "سند.txt"
        parsed = urllib.parse.urlparse(share["url"])
        token = parsed.path.strip("/").split("/")[0]
        assert len(token) >= 24, share["url"]
        local = f"http://127.0.0.1:{share['port']}{parsed.path}"
        try:
            urllib.request.urlopen(
                f"http://127.0.0.1:{share['port']}/wrong-token/x.txt",
                timeout=5,
            )
            raise AssertionError("expected 404 for wrong token")
        except urllib.error.HTTPError as exc:
            assert exc.code == 404, exc.code
        with urllib.request.urlopen(local, timeout=5) as resp:
            assert resp.read() == b"hello localsend"
            assert "attachment" in resp.headers.get("Content-Disposition", "")
        for _ in range(30):  # auto-stop after download
            try:
                urllib.request.urlopen(local, timeout=2).read()
            except Exception:
                break
            time.sleep(0.2)
        else:
            raise AssertionError("share server did not stop after download")
        share = localsend.start_share(str(src))
        assert localsend.stop_share() is True
        assert localsend.stop_share() is False
        print("share link ok")

        try:
            import pypdfium2 as pdfium
        except ImportError:
            print("localsend page extract: pypdfium2 missing, skipped")
            return
        pdf_path = tmp / "book.pdf"
        pdf = pdfium.PdfDocument.new()
        for _ in range(3):
            pdf.new_page(595, 842)
        pdf.save(str(pdf_path))
        pdf.close()
        page_pdf = localsend.extract_pdf_page(pdf_path, 2)
        assert page_pdf.name == "book-page-2.pdf", page_pdf
        doc = pdfium.PdfDocument(str(page_pdf))
        assert len(doc) == 1
        doc.close()
        r = localsend.send_file(
            "127.0.0.1", port, "http", str(pdf_path), page=3
        )
        assert r["fileName"] == "book-page-3.pdf" and r["page"] == 3, r
        assert received["bytes"][:4] == b"%PDF", received["bytes"][:8]
        try:
            localsend.extract_pdf_page(pdf_path, 99)
            raise AssertionError("expected page_out_of_range")
        except localsend.LocalSendError as exc:
            assert exc.code == "page_out_of_range", exc.code
        print("localsend page extract ok")
    finally:
        server.shutdown()
        server.server_close()


def test_excel() -> None:
    """Excel: .xlsx sheets index as pages (sheet name = label) and
    Persian cell text is searchable; numbers/dates stay readable."""
    import datetime

    try:
        from openpyxl import Workbook
    except ImportError:
        print("excel: openpyxl missing locally, skipped")
        return
    from ocr_by_mori import engine
    from ocr_by_mori.search_index import SearchIndex

    tmp = Path(tempfile.mkdtemp(prefix="ocr-by-mori-excel-"))
    xlsx = tmp / "حسابداری.xlsx"
    wb = Workbook()
    ws = wb.active
    ws.title = "فروش"
    ws.append(["نام مشتری", "مبلغ", "تاریخ"])
    ws.append(["شرکت دومان", 1500000, datetime.date(2026, 12, 15)])
    ws.append(["خانم رضایی", 2500.5, None])
    ws2 = wb.create_sheet("انبار")
    ws2.append(["کالا", "موجودی"])
    ws2.append(["زونکن آبی", 42])
    wb.create_sheet("خالی")
    wb.save(xlsx)

    texts, used_ocr, labels = engine.extract_texts(xlsx)
    assert used_ocr is False and labels == ["فروش", "انبار", "خالی"], labels
    assert "شرکت دومان | 1500000 | 2026-12-15" in texts[0], texts[0]
    assert "2500.5" in texts[0], texts[0]
    assert texts[2] == "شیت: خالی", texts[2]

    idx = SearchIndex(tmp / "index.db")
    fid = idx.register_file(str(xlsx), xlsx.stat().st_size, 1.0)
    idx.store_indexed_text(fid, texts, page_labels=labels)
    hits = idx.search("دومان")
    assert len(hits) == 1 and hits[0]["page"] == 1, hits
    assert hits[0]["sheet_label"] == "فروش", hits
    hits = idx.search("زونکن")
    assert hits and hits[0]["sheet_label"] == "انبار", hits
    pages = idx.get_file_text(fid)
    assert [pg["label"] for pg in pages] == labels, pages
    print("excel ok")

def main() -> int:
    test_keyword_search()
    test_excel()
    test_page_preview()
    test_localsend()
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
    assert ping["app_version"] == "0.9.5", ping
    assert ping["engine_version"] == "1.8.1", ping
    assert ping["model_version"] == "v10", ping
    print("ping ok:", ping["app_version"], ping["engine_version"], ping["model_version"])

    settings = call("get_settings")
    assert settings["theme"] == "light", settings  # default light
    assert settings["localsend_alias"] == "OCR by Mori", settings
    settings = call("set_settings", {"patch": {"theme": "dark"}})
    assert settings["theme"] == "dark", settings
    # Session restore keys round-trip through the whitelist.
    settings = call("set_settings", {"patch": {
        "language": "en",
        "last_query": "سند رسید",
        "last_selected_path": "C:/docs/book.pdf",
        "last_selected_page": 11,
    }})
    assert settings["language"] == "en", settings
    assert settings["last_query"] == "سند رسید", settings
    assert settings["last_selected_path"] == "C:/docs/book.pdf", settings
    assert settings["last_selected_page"] == 11, settings
    assert call("get_settings")["last_query"] == "سند رسید"
    settings = call("set_settings", {"patch": {"localsend_alias": "دفتر Mori"}})
    assert settings["localsend_alias"] == "دفتر Mori", settings
    assert call("get_settings")["localsend_alias"] == "دفتر Mori"
    settings = call("set_settings", {"patch": {"localsend_alias": "  "}})
    assert settings["localsend_alias"] == "OCR by Mori", settings
    print("settings ok")

    share_src = Path(tmp) / "share-me.txt"
    share_src.write_bytes(b"direct link")
    share = call("share_link", {"path": str(share_src)})
    assert share["shared"] and share["url"].startswith("http://"), share
    assert share["fileName"] == "share-me.txt", share
    assert call("share_stop")["stopped"] is True
    print("share commands ok")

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

    # App log: startup line is recorded, all three sections labelled.
    logs = call("get_logs", {"lines": 50})
    assert "===== app.log" in logs["text"], logs["text"][:200]
    assert "===== transfer.log" in logs["text"], logs["text"][:200]
    assert "===== apply-update.log" in logs["text"], logs["text"][:200]
    assert "backend start version=0.9.5" in logs["text"], logs["text"][:500]
    assert (Path(tmp) / "app.log").is_file()
    cleared = call("clear_logs")
    assert cleared["cleared"] is True, cleared
    logs = call("get_logs", {"lines": 50})
    assert "backend start" not in logs["text"], logs["text"][:500]
    print("app log ok")

    call("shutdown")
    proc.wait(timeout=10)
    print("SMOKE TEST PASSED")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
