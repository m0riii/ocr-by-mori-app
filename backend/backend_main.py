"""OCR by Mori v0.6 — Python backend sidecar.

The Flutter UI spawns this process (ocr-backend.exe in the release
zip, or `python backend_main.py` in dev) and talks to it over
stdin/stdout, one JSON object per line:

  request   {"id": 1, "cmd": "search", "params": {"query": "بانک"}}
  response  {"id": 1, "ok": true, "result": {...}}
            {"id": 1, "ok": false, "error": "..."}
  event     {"event": "index_progress", "data": {"done": 3, "total": 9}}

Long commands (convert_file, check_updates, download_update) run on
worker threads and emit progress events before their response, so the
UI never blocks. Indexing runs in the background exactly like v0.5
(Indexer + watchdog + periodic rescan) and reports via events.

All state (settings.json, archive.json, index.db) lives in the same
per-user app-data folder as v0.5, so upgrading keeps everything.
OCR_BY_MORI_DATA_DIR overrides that folder (tests / portable).
"""

from __future__ import annotations

import base64
import datetime
import io
import json
import os
import shutil
import subprocess
import sys
import threading
import webbrowser
from collections import OrderedDict
from pathlib import Path

# Make the bundled package importable both frozen and from source.
sys.path.insert(0, str(Path(__file__).resolve().parent))

from ocr_by_mori import APP_VERSION, ENGINE_VERSION, MODEL_VERSION, REPO, SUPPORT_EMAIL
from ocr_by_mori import archive as archive_store
from ocr_by_mori import (
    app_update,
    applog,
    engine,
    engine_update,
    license_lock,
    localsend,
    updater,
)
from ocr_by_mori.indexer import Indexer
from ocr_by_mori.paths import app_data_dir, load_settings, save_settings
from ocr_by_mori.search_index import SearchIndex, sha1_of

FA_DIGITS = str.maketrans("0123456789", "۰۱۲۳۴۵۶۷۸۹")
_TERMINAL_PUNCT = set("….:!؟?؛,،;")  # noqa: RUF001


def fa(value) -> str:
    """Western digits -> Persian digits for display."""
    return str(value).translate(FA_DIGITS)


def reflow_text(text: str) -> str:
    """Join fragmented OCR lines into flowing paragraphs (v0.5 viewer)."""
    out: list[str] = []
    buf = ""
    for raw in text.splitlines():
        line = raw.strip()
        if not line:
            if buf:
                out.append(buf)
                buf = ""
            out.append("")
            continue
        buf = f"{buf} {line}" if buf else line
        if line[-1] in _TERMINAL_PUNCT or len(buf) >= 120:
            out.append(buf)
            buf = ""
    if buf:
        out.append(buf)
    cleaned: list[str] = []
    for ln in out:
        if ln == "" and cleaned and cleaned[-1] == "":
            continue
        cleaned.append(ln)
    return "\n".join(cleaned)


# --------------------------------------------------------------- opening
def pdf_page_url(path: str, page: int) -> str | None:
    """File URL of a PDF with a #page=N fragment, or None for non-PDFs."""
    try:
        p = Path(path).resolve()
    except Exception:
        return None
    if p.suffix.lower() != ".pdf":
        return None
    try:
        return p.as_uri() + f"#page={max(int(page), 1)}"
    except Exception:
        return None


def find_edge() -> str | None:
    """Path of Microsoft Edge on Windows, or None when it is missing."""
    found = shutil.which("msedge")
    if found:
        return found
    for base in (os.environ.get("ProgramFiles(x86)"), os.environ.get("ProgramFiles")):
        if not base:
            continue
        cand = Path(base) / "Microsoft" / "Edge" / "Application" / "msedge.exe"
        if cand.exists():
            return str(cand)
    return None


def open_path(path: str) -> None:
    if sys.platform.startswith("win"):
        os.startfile(path)  # noqa: S606
    elif sys.platform == "darwin":
        subprocess.run(["open", path], check=False)  # noqa: S603
    else:
        subprocess.run(["xdg-open", path], check=False)  # noqa: S603


def open_pdf_at_page(path: str, page: int) -> None:
    """Open the source PDF directly at the given page (v0.4 behaviour):
    Edge with file URL + #page=N, default handler as fallback."""
    if sys.platform.startswith("win"):
        url = pdf_page_url(path, page)
        edge = find_edge()
        if url and edge:
            try:
                # --new-window: if Edge already has this PDF open,
                # reusing that tab ignores the #page=N fragment.
                subprocess.Popen([edge, "--new-window", url])  # noqa: S603
                return
            except Exception:
                pass
    open_path(path)


# ------------------------------------------------------------ page preview
PREVIEW_WIDTH = 1000  # fast first paint; UI upgrades on zoom
PREVIEW_WIDTH_HI = 1600
_IMAGE_SUFFIXES = {".png", ".jpg", ".jpeg", ".webp", ".bmp", ".tif", ".tiff"}


def _jpeg_bytes(image, quality: int = 65) -> bytes:
    buf = io.BytesIO()
    image.convert("RGB").save(buf, format="JPEG", quality=quality)
    return buf.getvalue()


# One open PdfDocument kept between previews: reopening a large
# binder PDF for every page was most of the spinner time.
_preview_doc = {"key": None, "doc": None}


def _cached_pdf(path: str, mtime: float):
    import pypdfium2 as pdfium

    key = (path, mtime)
    if _preview_doc["key"] != key:
        if _preview_doc["doc"] is not None:
            try:
                _preview_doc["doc"].close()
            except Exception:
                pass
        _preview_doc["doc"] = pdfium.PdfDocument(path)
        _preview_doc["key"] = key
    return _preview_doc["doc"]


def _disk_cache_file(path: str, page: int, mtime: float, width: int):
    import hashlib

    digest = hashlib.sha1(f"{path}|{mtime}|{page}|{width}".encode()).hexdigest()
    return app_data_dir() / "preview_cache" / f"{digest}.jpg"


def render_page_preview(path: str, page: int, width_req: int = PREVIEW_WIDTH) -> dict:
    """JPEG preview of one PDF page (or the image file itself),
    ~width px wide, base64. Errors come back as {"error": ...} so the
    UI can silently hide the preview instead of failing."""
    try:
        src = Path(path)
        if not src.exists():
            return {"error": "file not found"}
        suffix = src.suffix.lower()
        if suffix == ".pdf":
            doc = _cached_pdf(str(src), src.stat().st_mtime)
            if True:
                pages = len(doc)
                if pages == 0:
                    return {"error": "empty pdf"}
                page = max(1, min(int(page or 1), pages))
                pg = doc[page - 1]
                try:
                    width, _height = pg.get_size()
                    scale = width_req / width if width else 1.0
                    bitmap = pg.render(scale=scale)
                    try:
                        image = bitmap.to_pil()
                    finally:
                        bitmap.close()
                finally:
                    pg.close()
            quality = 65 if width_req <= 1000 else 78
            return {
                "image_base64": base64.b64encode(
                    _jpeg_bytes(image, quality)
                ).decode("ascii"),
                "page": page,
                "pages": pages,
            }
        if suffix in _IMAGE_SUFFIXES:
            from PIL import Image

            with Image.open(src) as image:
                image = image.convert("RGB")
                image.thumbnail((width_req, width_req * 4))
                return {
                    "image_base64": base64.b64encode(
                        _jpeg_bytes(image, 65 if width_req <= 1000 else 78)
                    ).decode("ascii"),
                    "page": 1,
                    "pages": 1,
                }
        return {"error": f"no preview for {suffix or 'this file'}"}
    except Exception as exc:  # noqa: BLE001
        return {"error": str(exc)}


# ----------------------------------------------------------------- core
def _models_up_to_date_text(result: dict) -> str:
    if result.get("engine_restart_required"):
        return "موتور جدید دانلود شده است؛ برای اعمال، برنامه را دوباره راه‌اندازی کنید."
    return "موتور به‌روز است ✓"


class Backend:
    def __init__(self, out) -> None:
        applog.info(
            "app",
            f"backend start version={APP_VERSION} "
            f"engine={engine_update.active_engine_version()} "
            f"model={engine.installed_model_version()}",
        )
        self.out = out
        self._write_lock = threading.Lock()
        self._index_lock = threading.Lock()
        # Downloaded engine code (full in-app update) wins over the
        # bundled ketab-ocr; rollback inside on import failure.
        engine_update.activate_downloaded_engine()
        self.settings = load_settings()
        localsend.set_alias(self.settings.get("localsend_alias"))
        self.index = SearchIndex()
        self._converting = False
        # Last few page-preview renders, keyed (path, page, mtime).
        self._preview_cache: OrderedDict[tuple, dict] = OrderedDict()
        self._preview_lock = threading.Lock()
        # One layout backfill at a time: OCR is heavy and duplicate
        # requests for the same page just wait, then hit the cache.
        self._layout_lock = threading.Lock()
        self.indexer = Indexer(
            SearchIndex(),
            on_progress=lambda d, t: self.emit(
                "index_progress", self._index_status(d, t)
            ),
            on_event=lambda k, p: self.emit(
                "index_event", {"kind": k, **(p or {})}
            ),
        )
        # File-transfer receiver (v0.9): listen on the LAN while the
        # app is open; incoming requests ask the user first.
        self._transfer_pending: dict = {}
        self._transfer_lock = threading.Lock()
        try:
            self._transfer_status = localsend.start_receiver(
                ask_cb=self._transfer_ask,
                progress_cb=lambda r, t, name: self.emit(
                    "transfer_receive_progress",
                    {"received": r, "total": t, "fileName": name,
                     "percent": round(r * 100 / t, 1) if t else 100},
                ),
                done_cb=lambda info: self.emit("transfer_received", info),
                default_dir=self._transfer_default_dir(),
            )
        except OSError as exc:
            applog.error("transfer", f"receiver not listening: {exc!r}")
            # Port taken (LocalSend app running here): sending still
            # works, receiving reports unavailable in the UI.
            self._transfer_status = {
                "listening": False, "alias": localsend.get_alias(),
                "error": str(exc),
            }
        else:
            applog.info(
                "transfer",
                f"receiver status={self._transfer_status}",
            )

    # ------------------------------------------------------------ io
    def send(self, obj: dict) -> None:
        line = json.dumps(obj, ensure_ascii=False)
        with self._write_lock:
            self.out.write(line + "\n")
            self.out.flush()

    def emit(self, event: str, data: dict) -> None:
        try:
            self.send({"event": event, "data": data})
        except Exception:
            pass

    def _index_status(self, done: int | None = None, total: int | None = None) -> dict:
        if done is None or total is None:
            with self._index_lock:
                stats = self.index.stats()
            done, total = stats["done"], stats["total"]
        idx = self.indexer
        # Overall percent: finished files + current file's page fraction.
        frac = 0.0
        if idx.current_pages > 0:
            frac = min(idx.current_page / idx.current_pages, 1.0)
        percent = round((done + frac) * 100 / total, 1) if total else 100
        return {
            "done": done,
            "total": total,
            "paused": idx.paused,
            "active": bool(total) and done < total,
            "percent": max(0, min(percent, 100)),
            "current_file": idx.current_file,
            "page": idx.current_page,
            "pages": idx.current_pages,
            "stage": idx.stage,
        }

    # -------------------------------------------------------- dispatch
    def handle(self, req: dict) -> None:
        rid = req.get("id")
        cmd = req.get("cmd") or ""
        params = req.get("params") or {}
        handler = getattr(self, f"cmd_{cmd}", None)
        if handler is None:
            applog.warn("cmd", f"unknown command: {cmd}")
            self.send({"id": rid, "ok": False, "error": f"unknown command: {cmd}"})
            return
        if getattr(handler, "_async", False):
            threading.Thread(
                target=self._run_async, args=(rid, handler, params), daemon=True
            ).start()
            return
        try:
            result = handler(params)
            self.send({"id": rid, "ok": True, "result": result})
        except Exception as exc:  # noqa: BLE001
            applog.exception("cmd", f"command {cmd} failed", exc)
            self.send({"id": rid, "ok": False, "error": str(exc)})

    def _run_async(self, rid, handler, params) -> None:
        try:
            result = handler(params)
            self.send({"id": rid, "ok": True, "result": result})
        except Exception as exc:  # noqa: BLE001
            applog.exception(
                "cmd", f"async command {handler.__name__} failed", exc
            )
            self.send({"id": rid, "ok": False, "error": str(exc)})

    # -------------------------------------------------------- commands
    def cmd_ping(self, _p: dict) -> dict:
        return {
            "app_version": APP_VERSION,
            "engine_version": engine_update.active_engine_version(),
            "model_version": engine.installed_model_version(),
            "support_email": SUPPORT_EMAIL,
            "repo": REPO,
            "engine_note": self._engine_note(),
            "license": license_lock.license_status(),
        }

    def _engine_note(self) -> str | None:
        """One-time «موتور کتاب از نسخهٔ X به نسخهٔ Y آپدیت شد» line after
        an app update, only when the bundled engine really
        is the new version."""
        note = self.settings.get("engine_update")
        if not isinstance(note, dict) or not note.get("to"):
            return None
        try:
            current = engine_update.active_engine_version()
        except Exception:
            current = None
        if current != note["to"]:
            self.settings.pop("engine_update", None)
            self.settings.pop("engine_update_shown", None)
            save_settings(self.settings)
            return None
        if self.settings.get("engine_update_shown"):
            return None
        self.settings["engine_update_shown"] = True
        save_settings(self.settings)
        return (
            f"موتور کتاب از نسخهٔ {fa(note.get('from') or '?')} "
            f"به نسخهٔ {fa(note['to'])} آپدیت شد"
        )

    def cmd_get_settings(self, _p: dict) -> dict:
        self.settings = load_settings()
        return dict(self.settings)

    def cmd_set_settings(self, p: dict) -> dict:
        patch = p.get("patch") or {}
        for key in (
            "theme",
            "github_token",
            "language",
            "last_update_check",
            "last_query",
            "last_selected_path",
            "last_selected_page",
            "localsend_alias",
            "transfer_save_dir",
            "transfer_save_asked",
            "last_seen_version",
            "engine_models_version",
            "text_view_mode",
        ):
            if key in patch:
                if key == "github_token" and not patch[key]:
                    self.settings.pop("github_token", None)
                elif key == "localsend_alias":
                    # Sanitised (trimmed, capped, default when blank)
                    # and applied to the LocalSend identity at once.
                    self.settings[key] = localsend.set_alias(patch[key])
                else:
                    self.settings[key] = patch[key]
        save_settings(self.settings)
        return dict(self.settings)

    # folders / indexing
    def cmd_list_folders(self, _p: dict) -> dict:
        with self._index_lock:
            return {"folders": self.index.list_folders()}

    def cmd_add_folder(self, p: dict) -> dict:
        path = p["path"]
        self.indexer.add_folder(path)
        return {"folders": self.index.list_folders(), **self._index_status()}

    def cmd_remove_folder(self, p: dict) -> dict:
        self.indexer.remove_folder(p["path"])
        return {"folders": self.index.list_folders(), **self._index_status()}

    def cmd_index_status(self, _p: dict) -> dict:
        return self._index_status()

    def cmd_pause_indexing(self, _p: dict) -> dict:
        self.indexer.pause()
        return self._index_status()

    def cmd_resume_indexing(self, _p: dict) -> dict:
        self.indexer.resume()
        return self._index_status()

    def cmd_rescan(self, _p: dict) -> dict:
        return self.indexer.rescan()

    # search + history
    def cmd_search(self, p: dict) -> dict:
        """Live search as the user types. History is recorded ONLY when
        params.record is true (the UI sends that on submit / Enter /
        history-chip click) — v0.5 bug: every keystroke fragment was
        saved as its own history chip."""
        query = (p.get("query") or "").strip()
        if not query:
            return {"results": []}
        try:
            return self._search(query, p)
        except Exception as exc:  # noqa: BLE001
            applog.exception("search", f"search failed query={query!r}", exc)
            raise

    def _search(self, query: str, p: dict) -> dict:
        with self._index_lock:
            results = self.index.search(query, int(p.get("limit") or 100))
            if p.get("record"):
                try:
                    self.index.record_search(query, len(results))
                except Exception:
                    pass
        for r in results:
            r["snippet"] = reflow_text(r.get("snippet") or "")
        return {"results": results}

    def cmd_history_list(self, p: dict) -> dict:
        with self._index_lock:
            return {"history": self.index.list_history(int(p.get("limit") or 8))}

    def cmd_history_add(self, p: dict) -> dict:
        with self._index_lock:
            self.index.record_search(p.get("query") or "", int(p.get("result_count") or 0))
            return {"history": self.index.list_history(8)}

    def cmd_history_clear(self, _p: dict) -> dict:
        with self._index_lock:
            self.index.clear_history()
        return {"history": []}

    # archive / viewer
    def cmd_archive_list(self, _p: dict) -> dict:
        # v1.0.2: lazy one-time backfill of the offline document tags
        # for rows indexed before the classifier existed (fast: only
        # files still missing doc_type are touched, once per run).
        if not getattr(self, "_doc_backfill_done", False):
            self._doc_backfill_done = True
            try:
                with self._index_lock:
                    n = self.index.backfill_doc_types()
                if n:
                    applog.info("index", f"doc_type backfill tagged={n}")
            except Exception as exc:  # noqa: BLE001
                applog.warn("index", f"doc_type backfill failed: {exc!r}")
        with self._index_lock:
            files = self.index.list_files()
        return {"files": files, "books": archive_store.load_archive()}

    def cmd_set_doc_type(self, p: dict) -> dict:
        """Manual document-type override from the archive card menu.

        params: file_id, doc_type (a known code, '' to clear, or 'auto'
        to return the file to the automatic classifier).
        """
        file_id = int(p["file_id"])
        with self._index_lock:
            row = self.index.set_doc_type(file_id, p.get("doc_type"))
        if row is None:
            raise ValueError("file not found")
        return {"file": row}

    def cmd_get_book_pages(self, p: dict) -> dict:
        file_id = int(p["file_id"])
        with self._index_lock:
            row = self.index.conn.execute(
                "SELECT * FROM files WHERE id=?", (file_id,)
            ).fetchone()
            pages = self.index.get_file_text(file_id)
        if row is None:
            raise ValueError("file not found")
        # No layout backfill here: opening a huge binder must stay
        # fast. Pages indexed before v0.9.7 have layout=NULL; the
        # viewer asks ensure_page_layout for the visible page only
        # (embedded boxes, or single-page OCR for scans — the old
        # whole-document embedded backfill returned None for any
        # scanned binder, so layout mode silently showed plain
        # text, Mori's bill screenshot).
        # Excel sheet text is table rows: reflow would glue them into
        # one paragraph, so it is returned exactly as indexed.
        is_excel = Path(row["path"]).suffix.lower() in engine.EXCEL_SUFFIXES
        return {
            "file": dict(row),
            "pages": [
                {
                    "page": pg["page"],
                    "label": pg.get("label"),
                    "text": pg["text"] if is_excel else reflow_text(pg["text"]),
                    "layout": pg.get("layout"),
                }
                for pg in pages
            ],
        }

    def cmd_ensure_page_layout(self, p: dict) -> dict:
        """Layout for one page, backfilled on demand and cached.

        Pre-v0.9.7 indexes have no layout; scans have no embedded
        text either, so this re-runs OCR on the single visible
        page (Ketab line boxes) instead of re-indexing the binder.
        Serialized by _layout_lock; repeat calls hit the DB cache.
        """
        file_id = int(p["file_id"])
        page = int(p["page"])
        with self._layout_lock:
            with self._index_lock:
                row = self.index.conn.execute(
                    "SELECT * FROM files WHERE id=?", (file_id,)
                ).fetchone()
                cached = self.index.get_page_layout(file_id, page)
            if row is None:
                raise ValueError("file not found")
            if cached:
                return {"file_id": file_id, "page": page, "layout": cached}
            src = Path(row["path"])
            if not src.is_file():
                return {
                    "file_id": file_id,
                    "page": page,
                    "layout": None,
                    "error": "source_missing",
                }
            try:
                layout = engine.page_layout(src, page)
            except Exception as exc:  # noqa: BLE001
                applog.exception("layout", f"page layout failed {src} p{page}", exc)
                return {
                    "file_id": file_id,
                    "page": page,
                    "layout": None,
                    "error": str(exc)[:200],
                }
            if layout:
                with self._index_lock:
                    self.index.set_page_layout(file_id, page, layout)
            return {"file_id": file_id, "page": page, "layout": layout}

    cmd_ensure_page_layout._async = True  # type: ignore[attr-defined]

    def cmd_page_preview(self, p: dict) -> dict:
        path = p.get("path") or ""
        page = int(p.get("page") or 1)
        try:
            mtime = Path(path).stat().st_mtime
        except Exception:
            mtime = 0.0
        width = int(p.get("width") or PREVIEW_WIDTH)
        width = PREVIEW_WIDTH_HI if width > 1200 else PREVIEW_WIDTH
        key = (path, page, mtime, width)
        # Serialize renders: pdfium is not thread-safe and concurrent
        # preview threads hung forever (spinner on reopen, v0.8).
        # The lock also guards the cache; renders are ~100ms each.
        with self._preview_lock:
            hit = self._preview_cache.get(key)
            if hit is not None:
                self._preview_cache.move_to_end(key)
                return hit
            cache_file = _disk_cache_file(path, page, mtime, width)
            if cache_file.is_file():
                result = {
                    "image_base64": base64.b64encode(
                        cache_file.read_bytes()
                    ).decode("ascii"),
                    "page": page,
                }
            else:
                with engine.PDFIUM_LOCK:
                    result = render_page_preview(path, page, width)
                if "image_base64" in result:
                    try:
                        cache_file.parent.mkdir(parents=True, exist_ok=True)
                        cache_file.write_bytes(
                            base64.b64decode(result["image_base64"])
                        )
                    except Exception:
                        pass
            if "image_base64" in result:
                self._preview_cache[key] = result
                while len(self._preview_cache) > 24:
                    self._preview_cache.popitem(last=False)
            return result

    # Rendering must not block the stdin loop / other commands.
    cmd_page_preview._async = True  # type: ignore[attr-defined]

    def cmd_export_page_pdf(self, p: dict) -> dict:
        """Save one PDF page as its own PDF at a user-chosen path.

        The UI picks out_path with a save dialog; extraction reuses
        localsend.extract_pdf_page (pypdfium2 under PDFIUM_LOCK).
        """
        src = Path(p.get("path") or "")
        page = int(p.get("page") or 1)
        out = Path(p.get("out_path") or "")
        try:
            if not src.is_file():
                raise localsend.LocalSendError("not_found", "فایل پیدا نشد.")
            if src.suffix.lower() != ".pdf":
                raise localsend.LocalSendError(
                    "not_pdf", "خروجی PDF فقط برای فایل PDF ممکن است."
                )
            if not str(out):
                raise localsend.LocalSendError(
                    "no_out_path", "مسیر ذخیره انتخاب نشده است."
                )
            if out.suffix.lower() != ".pdf":
                out = out.with_name(out.name + ".pdf")
            if out.resolve() == src.resolve():
                raise localsend.LocalSendError(
                    "same_path", "نمی‌شود روی خود فایل اصلی ذخیره کرد."
                )
            extracted = localsend.extract_pdf_page(src, page)
            try:
                out.parent.mkdir(parents=True, exist_ok=True)
                # Write beside the target, then replace, so a failed
                # copy never leaves a half-written PDF behind.
                tmp_out = out.with_name(out.name + ".tmp")
                shutil.copyfile(extracted, tmp_out)
                tmp_out.replace(out)
            finally:
                shutil.rmtree(extracted.parent, ignore_errors=True)
            return {
                "exported": True,
                "path": str(out),
                "page": page,
                "size": out.stat().st_size,
            }
        except localsend.LocalSendError as exc:
            return {"exported": False, "error_code": exc.code, "error": exc.message}
        except Exception as exc:  # disk full, permission, bad PDF, ...
            return {"exported": False, "error_code": "export_failed", "error": str(exc)}

    cmd_export_page_pdf._async = True  # type: ignore[attr-defined]

    def cmd_delete_book(self, p: dict) -> dict:
        if p.get("file_id"):
            with self._index_lock:
                self.index.remove_file(int(p["file_id"]))
        if p.get("source"):
            archive_store.remove_by_source(p["source"])
        return {"deleted": True}

    # conversion (async, progress events)
    def cmd_convert_file(self, p: dict) -> dict:
        src = Path(p["path"])
        if self._converting:
            raise ValueError("تبدیل دیگری در حال انجام است.")
        if not src.exists():
            raise ValueError("فایل پیدا نشد.")
        if src.suffix.lower() in engine.EXCEL_SUFFIXES:
            return self._index_excel_file(src)
        self._converting = True
        try:
            result = engine.convert_book(
                src,
                status_cb=lambda s: self.emit("convert_status", {"text": s}),
                progress_cb=lambda done, total: self.emit(
                    "convert_progress", {"done": done, "total": total}
                ),
            )
        except Exception as exc:
            applog.exception("convert", f"convert failed path={src}", exc)
            self.emit("convert_error", {"error": str(exc)})
            raise
        finally:
            self._converting = False
        entry = archive_store.add_book(
            title=result["title"],
            source=result["source"],
            pages=result["pages"],
            out_dir=result["out_dir"],
            epub=result["epub"],
            html=result["html"],
            searchable_pdf=result["searchable_pdf"],
            text_file=result["text_file"],
        )
        # Index the converted book too, so it is searchable right away.
        row = None
        try:
            idx = SearchIndex()
            st = Path(result["source"]).stat()
            file_id = idx.register_file(
                result["source"], st.st_size, st.st_mtime, result["title"]
            )
            idx.store_indexed_text(
                file_id,
                result.get("page_texts") or [],
                page_layouts=result.get("page_layouts"),
                sha1=sha1_of(result["source"]),
                outputs={
                    "epub": result["epub"],
                    "html": result["html"],
                    "searchable_pdf": result["searchable_pdf"],
                    "text_file": result["text_file"],
                },
            )
            row = idx.file_row(result["source"])
        except Exception:
            row = None
        done = {"book": row or entry}
        self.emit("convert_done", done)
        return done

    cmd_convert_file._async = True  # type: ignore[attr-defined]

    def _index_excel_file(self, src: Path) -> dict:
        """Dropped/picked Excel file: index its sheets directly (the
        text is ready-made, there is nothing to OCR-convert)."""
        self.emit("convert_status", {"text": "در حال خواندن فایل اکسل…"})
        texts, _used_ocr, labels, layouts = engine.extract_with_layout(
            src,
            progress_cb=lambda done, total: self.emit(
                "convert_progress", {"done": done, "total": total}
            ),
        )
        st = src.stat()
        with self._index_lock:
            file_id = self.index.register_file(
                str(src), st.st_size, st.st_mtime, src.stem
            )
            self.index.store_indexed_text(
                file_id, texts, sha1=sha1_of(src), page_labels=labels,
                page_layouts=layouts,
            )
            row = self.index.file_row(str(src))
        applog.info(
            "index", f"indexed excel {src} sheets={len(texts)}"
        )
        done = {"book": row}
        self.emit("convert_done", done)
        return done

    # LocalSend: send a file (or one PDF page) to a LAN device
    def cmd_localsend_discover(self, p: dict) -> dict:
        localsend.announce_now()
        return {"devices": localsend.discover(float(p.get("timeout") or 6.0))}

    cmd_localsend_discover._async = True  # type: ignore[attr-defined]

    def cmd_localsend_send(self, p: dict) -> dict:
        def progress(sent: int, total: int) -> None:
            self.emit(
                "localsend_progress",
                {
                    "sent": sent,
                    "total": total,
                    "percent": int(sent * 100 / total) if total else 100,
                },
            )

        try:
            return localsend.send_file(
                ip=p["ip"],
                port=int(p.get("port") or localsend.PORT),
                protocol=p.get("protocol") or "",
                path=p["path"],
                page=int(p["page"]) if p.get("page") else None,
                pin=p.get("pin") or None,
                progress_cb=progress,
            )
        except localsend.LocalSendError as exc:
            applog.error(
                "transfer", f"send failed {exc.code}: {exc.message}"
            )
            return {"sent": False, "error_code": exc.code, "error": exc.message}

    cmd_localsend_send._async = True  # type: ignore[attr-defined]

    # Direct link share: no-install LAN download link (token URL).
    def cmd_share_link(self, p: dict) -> dict:
        try:
            result = localsend.start_share(
                path=p["path"],
                page=int(p["page"]) if p.get("page") else None,
            )
            return {"shared": True, **result}
        except localsend.LocalSendError as exc:
            return {"shared": False, "error_code": exc.code, "error": exc.message}

    cmd_share_link._async = True  # type: ignore[attr-defined]

    def cmd_share_stop(self, _p: dict) -> dict:
        return {"stopped": localsend.stop_share()}

    # ---- file transfer page (v0.9) ----
    def _transfer_default_dir(self) -> str:
        saved = (self.settings.get("transfer_save_dir") or "").strip()
        if saved:
            return saved
        return str(Path.home() / "Downloads" / "Documents OCR")

    def _transfer_ask(self, sender: dict, files: list) -> dict:
        """Block the receiver HTTP thread until the UI decides."""
        import uuid as _uuid

        request_id = _uuid.uuid4().hex
        event = threading.Event()
        with self._transfer_lock:
            self._transfer_pending[request_id] = {
                "event": event, "decision": None,
            }
        self.emit(
            "transfer_request",
            {
                "request_id": request_id,
                "sender": sender,
                "files": files,
                "save_dir": self._transfer_default_dir(),
                "ask_save_dir": not self.settings.get("transfer_save_asked"),
            },
        )
        # Generous wait: the user may be away from the keyboard.
        event.wait(timeout=300)
        with self._transfer_lock:
            entry = self._transfer_pending.pop(request_id, {})
        return entry.get("decision") or {"accept": False}

    def cmd_transfer_status(self, _p: dict) -> dict:
        status = dict(getattr(self, "_transfer_status", {}) or {})
        status.update(localsend.receiver_status())
        status["save_dir"] = self._transfer_default_dir()
        status["ask_save_dir"] = not self.settings.get("transfer_save_asked")
        return status

    def cmd_transfer_decide(self, p: dict) -> dict:
        request_id = p.get("request_id") or ""
        decision = {
            "accept": bool(p.get("accept")),
            "save_dir": (p.get("save_dir") or "").strip()
            or self._transfer_default_dir(),
        }
        if decision["accept"] and p.get("remember"):
            self.settings["transfer_save_dir"] = decision["save_dir"]
            self.settings["transfer_save_asked"] = True
            save_settings(self.settings)
        with self._transfer_lock:
            entry = self._transfer_pending.get(request_id)
            if entry:
                entry["decision"] = decision
                entry["event"].set()
        return {"decided": bool(entry)}

    def cmd_transfer_send_files(self, p: dict) -> dict:
        def progress(sent: int, total: int) -> None:
            self.emit(
                "transfer_send_progress",
                {"sent": sent, "total": total,
                 "percent": round(sent * 100 / total, 1) if total else 100},
            )

        try:
            return localsend.send_files(
                ip=p["ip"],
                port=int(p.get("port") or localsend.PORT),
                protocol=p.get("protocol") or "",
                paths=p.get("paths") or [],
                pin=p.get("pin") or None,
                progress_cb=progress,
            )
        except localsend.LocalSendError as exc:
            applog.error(
                "transfer", f"send failed {exc.code}: {exc.message}"
            )
            return {"sent": False, "error_code": exc.code, "error": exc.message}

    cmd_transfer_send_files._async = True  # type: ignore[attr-defined]

    # opening things
    def cmd_open_path(self, p: dict) -> dict:
        open_path(p["path"])
        return {"opened": True}

    def cmd_open_pdf_at_page(self, p: dict) -> dict:
        open_pdf_at_page(p["path"], int(p.get("page") or 1))
        return {"opened": True}

    def cmd_open_url(self, p: dict) -> dict:
        webbrowser.open(p["url"])
        return {"opened": True}

    # updates
    def cmd_check_updates(self, p: dict) -> dict:
        manual = bool(p.get("manual"))
        applog.info("update", f"check updates manual={manual}")
        result = updater.check_updates(
            github_token=self.settings.get("github_token") or None
        )
        # Full in-app engine update: compare PyPI latest against the
        # newest code we have (running or downloaded awaiting
        # restart) — never against the bundled code alone, which
        # re-lit the NEW badge forever after an update.
        info = engine_update.engine_info()
        result["engine_active_version"] = info["active_engine_version"]
        result["engine_restart_required"] = bool(info["restart_required"])
        if result.get("engine_latest"):
            result["engine_newer"] = updater.is_newer(
                result["engine_latest"], info["effective_engine_version"]
            )
        result["engine_models_up_to_date"] = bool(
            result.get("engine_latest") and not result.get("engine_newer")
        )
        applog.info(
            "update",
            f"check result offline={result.get('offline')} "
            f"app_latest={result.get('app_latest')} "
            f"app_newer={result.get('app_newer')} "
            f"app_check_error={result.get('app_check_error')} "
            f"engine_latest={result.get('engine_latest')} "
            f"engine_newer={result.get('engine_newer')}",
        )
        result["app_text"], result["engine_text"] = self._update_texts(result)
        # Never leak asset internals the UI does not need beyond name/url.
        asset = updater.asset_for_current_platform(result.get("app_assets") or [])
        result["asset"] = (
            {
                "name": asset.get("name"),
                "url": asset.get("browser_download_url"),
                "size": asset.get("size"),
                # GitHub asset digest, e.g. "sha256:<hex>" when present.
                "digest": asset.get("digest"),
                "version": result.get("app_latest"),
            }
            if asset
            else None
        )
        # A staged update (downloaded earlier, «بعداً» chosen) is
        # offered again instead of downloading it twice.
        result["staged_update"] = app_update.staged_status()
        result.pop("app_assets", None)
        if manual:
            self.settings.pop("engine_update", None)
            self.settings.pop("engine_update_shown", None)
            save_settings(self.settings)
        elif result.get("app_newer") or result.get("engine_newer"):
            # Periodic (10-day) check: notify only, never install
            # silently. Up-to-date / failed checks stay silent.
            self.emit(
                "update_available",
                {
                    "app_newer": bool(result.get("app_newer")),
                    "app_latest": result.get("app_latest"),
                    "engine_newer": bool(result.get("engine_newer")),
                    "engine_latest": result.get("engine_latest"),
                    "app_text": result["app_text"],
                    "engine_text": result["engine_text"],
                },
            )
        return result

    cmd_check_updates._async = True  # type: ignore[attr-defined]

    def _update_texts(self, result: dict) -> tuple[str, str]:
        """The two settings status lines, wording carried over from v0.5.
        A failed app check is never reported as «up to date»."""
        if result.get("offline"):
            return (
                "بررسی به‌روزرسانی ناموفق بود (آفلاین).",
                "بررسی به‌روزرسانی ناموفق بود (آفلاین).",
            )
        if result.get("app_check_error"):
            err = result["app_check_error"]
            if err == "private_or_not_found":
                # No token UI in Settings any more: neutral wording,
                # never tell the user to enter a token.
                app_text = "به‌روزرسانی برنامه فعلاً در دسترس نیست"
            elif err == "rate_limited":
                app_text = (
                    "بررسی نسخهٔ برنامه ناموفق بود — محدودیت GitHub؛ "
                    "کمی بعد دوباره امتحان کنید."
                )
            else:
                app_text = f"بررسی نسخهٔ برنامه ناموفق بود ({err})."
            engine_text = (
                f"موتور جدید Ketab OCR نسخهٔ {fa(result['engine_latest'])} منتشر شده است."
                if result.get("engine_newer")
                else _models_up_to_date_text(result)
            )
            return app_text, engine_text
        if result.get("app_newer"):
            app_text = f"نسخهٔ جدید برنامه {fa(result['app_latest'])} منتشر شده است."
            engine_text = (
                f"موتور جدید Ketab OCR نسخهٔ {fa(result['engine_latest'])} "
                "منتشر شده است — از تنظیمات آپدیت کنید."
                if result.get("engine_newer")
                else _models_up_to_date_text(result)
            )
            return app_text, engine_text
        if result.get("engine_newer"):
            return (
                "برنامه به‌روز است ✓",
                f"موتور جدید Ketab OCR نسخهٔ {fa(result['engine_latest'])} "
                "منتشر شده است — از تنظیمات آپدیت کنید.",
            )
        return "برنامه به‌روز است ✓", _models_up_to_date_text(result)

    def cmd_update_check_tick(self, _p: dict) -> dict:
        """Called by the UI at startup. Runs the update check in the
        background at most once every 10 days (no UI toggle); the
        check itself emits 'update_available' only when an app or
        engine update exists, and stays silent otherwise."""
        now = datetime.datetime.now()
        last_raw = self.settings.get("last_update_check") or self.settings.get(
            "last_auto_check"
        )
        last = None
        if isinstance(last_raw, str) and last_raw:
            try:
                last = datetime.datetime.fromisoformat(last_raw)
            except ValueError:
                last = None
        if last is not None and now - last < datetime.timedelta(days=10):
            return {"ran": False}
        self.settings["last_update_check"] = now.isoformat(timespec="seconds")
        self.settings.pop("auto_update", None)
        self.settings.pop("last_auto_check", None)
        save_settings(self.settings)
        threading.Thread(
            target=lambda: self.cmd_check_updates({"manual": False}),
            daemon=True,
        ).start()
        return {"ran": True}

    # App self-update: staged download -> Telegram-style restart
    # prompt -> updater script swaps folders after the app exits.
    def cmd_app_update_status(self, _p: dict) -> dict:
        return app_update.staged_status()

    def cmd_app_update_download(self, p: dict) -> dict:
        applog.info(
            "update", f"app update download version={p.get('version')}"
        )
        return app_update.download_and_stage(
            p.get("url") or "",
            p.get("version") or "",
            expected_size=int(p["size"]) if p.get("size") else None,
            sha256=p.get("digest") or p.get("sha256"),
            progress_cb=lambda done, total: self.emit(
                "app_update_progress",
                {
                    "done": done,
                    "total": total,
                    "percent": int(done * 100 / total) if total else 0,
                },
            ),
        )

    cmd_app_update_download._async = True  # type: ignore[attr-defined]

    def cmd_app_update_install(self, p: dict) -> dict:
        # Launches the updater script; the UI exits immediately after.
        applog.info("update", "app update install launch requested")
        return app_update.launch_staged_install(int(p.get("app_pid") or 0))

    # Legacy command names kept as guarded aliases (no arbitrary
    # URL/path install any more).
    def cmd_download_update(self, p: dict) -> dict:
        return self.cmd_app_update_download(p)

    cmd_download_update._async = True  # type: ignore[attr-defined]

    def cmd_install_update(self, p: dict) -> dict:
        return self.cmd_app_update_install(p)

    # engine update (Settings -> «موتور کتاب»)
    def cmd_engine_info(self, _p: dict) -> dict:
        return engine_update.engine_info()

    def cmd_check_engine_update(self, _p: dict) -> dict:
        return engine_update.check_engine_update()

    cmd_check_engine_update._async = True  # type: ignore[attr-defined]

    def cmd_update_engine(self, _p: dict) -> dict:
        applog.info("engine", "engine update started")
        return engine_update.update_engine(
            progress_cb=lambda done, total: self.emit(
                "engine_update_progress", {"done": done, "total": total}
            )
        )

    cmd_update_engine._async = True  # type: ignore[attr-defined]

    def cmd_reload_models(self, _p: dict) -> dict:
        engine.reload_models()
        return {"reloaded": True, **engine_update.engine_info()}

    # app log viewer (Settings «لاگ برنامه»)
    def cmd_get_logs(self, p: dict) -> dict:
        return applog.read_logs(int(p.get("lines") or 300))

    def cmd_clear_logs(self, _p: dict) -> dict:
        return applog.clear_logs()

    # license lock (v0.9.7): trial / HWID / .lic install
    def cmd_license_status(self, _p: dict) -> dict:
        return license_lock.license_status()

    def cmd_license_install(self, p: dict) -> dict:
        content = p.get("content") or ""
        if not content and p.get("path"):
            content = Path(p["path"]).read_text(encoding="utf-8")
        result = license_lock.install_license(content)
        applog.info(
            "license",
            f"install installed={result.get('installed')} "
            f"status={result.get('status')}",
        )
        return result

    def cmd_shutdown(self, _p: dict) -> dict:
        applog.info("app", "backend shutdown")
        threading.Timer(0.2, lambda: os._exit(0)).start()
        return {"bye": True}


def main() -> None:
    # JSON lines on stdout must never mix with stray prints: force
    # UTF-8 and keep stdout for the protocol only.
    try:
        sys.stdout.reconfigure(encoding="utf-8")  # type: ignore[attr-defined]
        sys.stdin.reconfigure(encoding="utf-8")  # type: ignore[attr-defined]
    except Exception:
        pass
    try:
        backend = Backend(sys.stdout)
    except Exception as exc:  # noqa: BLE001
        applog.exception("app", "backend failed to start", exc)
        raise
    backend.emit(
        "ready",
        {
            "app_version": APP_VERSION,
            "engine_version": engine_update.active_engine_version(),
            "model_version": engine.installed_model_version(),
        },
    )
    threading.Timer(1.0, backend.indexer.start).start()
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except Exception:
            continue
        backend.handle(req)
    try:
        backend.indexer.stop()
    except Exception:
        pass


if __name__ == "__main__":
    main()
