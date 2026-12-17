"""Background folder indexer.

Walks the user's source folder(s), indexes every PDF/image one by one
(fast embedded-text path for born-digital PDFs, Ketab OCR for scans),
stores the text in the SQLite FTS5 index, and keeps going in the background
so the UI stays responsive.

- Gradual + resumable: state lives in the index DB; a restart picks up
  where it stopped. Files already indexed and unchanged (same path, size
  and mtime) are skipped; newly added files are picked up on launch and
  (when the folder watcher works) while running.
- Pause/resume: pausing takes effect after the current file finishes.
"""

from __future__ import annotations

import os
import threading
import time
from pathlib import Path
from typing import Callable

from . import applog, engine
from .search_index import SearchIndex, sha1_of

SUPPORTED_SUFFIXES = {
    ".pdf", ".png", ".jpg", ".jpeg", ".webp", ".bmp", ".tif", ".tiff",
    # Excel: text is read directly (one sheet = one page), no OCR.
    ".xlsx", ".xlsm",
}

# Rescan the folders for new/changed files at most this often (seconds).
RESCAN_INTERVAL = 300


class Indexer:
    def __init__(
        self,
        index: SearchIndex,
        on_progress: Callable[[int, int], None] | None = None,
        on_event: Callable[[str, dict], None] | None = None,
    ) -> None:
        self.index = index
        self.on_progress = on_progress
        self.on_event = on_event
        self._stop = threading.Event()
        self._paused = threading.Event()  # set = paused
        self._wake = threading.Event()
        self._thread: threading.Thread | None = None
        self._watcher = None
        self._last_rescan = 0.0
        # Live per-page progress of the file being indexed now, so the
        # UI can show a real percentage + stage for one big file
        # instead of an empty bar until the whole file finishes.
        self.current_file = ""
        self.current_page = 0
        self.current_pages = 0
        self.stage = ""
        self._last_page_emit = 0.0

    # ---------- lifecycle ----------
    def start(self) -> None:
        if self._thread and self._thread.is_alive():
            return
        self._stop.clear()
        self._thread = threading.Thread(target=self._run, daemon=True)
        self._thread.start()
        self._start_watcher()

    def stop(self) -> None:
        self._stop.set()
        self._wake.set()
        self._stop_watcher()

    def pause(self) -> None:
        self._paused.set()
        self._emit("paused", {})

    def resume(self) -> None:
        self._paused.clear()
        self._wake.set()
        self._emit("resumed", {})

    @property
    def paused(self) -> bool:
        return self._paused.is_set()

    def nudge(self) -> None:
        self._wake.set()

    def _emit(self, kind: str, payload: dict) -> None:
        if self.on_event:
            try:
                self.on_event(kind, payload)
            except Exception:
                pass

    # ---------- folders ----------
    def add_folder(self, path: str) -> None:
        applog.info("index", f"add folder {path}")
        self.index.add_folder(path)
        self._start_watcher_for(path)
        self.rescan()
        self.nudge()

    def remove_folder(self, path: str) -> None:
        applog.info("index", f"remove folder {path}")
        self.index.remove_folder(path)
        self._stop_watcher()
        self._start_watcher()
        self.nudge()

    # ---------- scanning ----------
    def rescan(self) -> dict:
        """Walk folders, register new/changed files as pending. Returns counts."""
        self._last_rescan = time.time()
        found = new = 0
        for folder in self.index.list_folders():
            root = Path(folder)
            if not root.is_dir():
                continue
            for dirpath, dirnames, filenames in os.walk(root):
                dirnames[:] = [d for d in dirnames if not d.startswith(".")]
                for name in filenames:
                    if name.startswith("."):
                        continue
                    p = Path(dirpath) / name
                    if p.suffix.lower() not in SUPPORTED_SUFFIXES:
                        continue
                    found += 1
                    try:
                        st = p.stat()
                    except OSError:
                        continue
                    if self.index.needs_index(str(p), st.st_size, st.st_mtime):
                        self.index.register_file(
                            str(p), st.st_size, st.st_mtime
                        )
                        new += 1
        stats = self.index.stats()
        if new:
            applog.info(
                "index",
                f"rescan found={found} new={new} "
                f"done={stats['done']}/{stats['total']}",
            )
        self._report_progress(stats)
        return {"found": found, "new": new, **stats}

    def _report_progress(self, stats: dict | None = None) -> None:
        stats = stats or self.index.stats()
        if self.on_progress:
            try:
                self.on_progress(stats["done"], stats["total"])
            except Exception:
                pass

    # ---------- main loop ----------
    def _run(self) -> None:
        self.rescan()
        while not self._stop.is_set():
            if self._paused.is_set():
                self._wake.wait(timeout=1.0)
                self._wake.clear()
                continue
            if time.time() - self._last_rescan > RESCAN_INTERVAL:
                self.rescan()
            row = self._next_pending()
            if row is None:
                self._report_progress()
                self._wake.wait(timeout=5.0)
                self._wake.clear()
                continue
            self._index_one(row)
            self._report_progress()

    def _next_pending(self) -> dict | None:
        rows = self.index.conn.execute(
            "SELECT * FROM files WHERE status='pending' ORDER BY path LIMIT 1"
        ).fetchall()
        return dict(rows[0]) if rows else None

    def _index_one(self, row: dict) -> None:
        path = row["path"]
        file_id = row["id"]
        self.index.set_status(file_id, "indexing")
        self._emit("file_start", {"path": path})
        self.current_file = Path(path).name
        self.current_page = 0
        self.current_pages = 0
        self.stage = ""
        self._report_progress()

        def _on_page(page: int, pages: int) -> None:
            self.current_page = page
            self.current_pages = pages
            now = time.time()
            if now - self._last_page_emit >= 0.25 or page >= pages:
                self._last_page_emit = now
                self._report_progress()

        def _on_stage(stage: str) -> None:
            self.stage = stage
            self._report_progress()

        try:
            st = Path(path).stat()
            page_texts, used_ocr, page_labels, page_layouts = engine.extract_with_layout(
                Path(path),
                progress_cb=_on_page,
                status_cb=_on_stage,
            )
            self.index.store_indexed_text(
                file_id,
                page_texts,
                sha1=sha1_of(path),
                page_labels=page_labels,
                page_layouts=page_layouts,
            )
            applog.info(
                "index",
                f"indexed {path} pages={len(page_texts)} ocr={used_ocr}",
            )
            self._emit(
                "file_done",
                {"path": path, "pages": len(page_texts), "ocr": used_ocr},
            )
        except FileNotFoundError:
            applog.warn("index", f"file gone, removed from index: {path}")
            self.index.conn.execute(
                "DELETE FROM files WHERE id=?", (file_id,)
            )
            self.index.conn.commit()
            self._emit("file_gone", {"path": path})
        except Exception as exc:  # noqa: BLE001
            applog.exception("index", f"indexing failed {path}", exc)
            self.index.set_status(file_id, "error", str(exc)[:500])
            self._emit("file_error", {"path": path, "error": str(exc)[:200]})
        finally:
            self.current_file = ""
            self.current_page = 0
            self.current_pages = 0
            self.stage = ""
            self._report_progress()

    # ---------- folder watcher (best effort) ----------
    def _start_watcher(self) -> None:
        for folder in self.index.list_folders():
            self._start_watcher_for(folder)

    def _start_watcher_for(self, folder: str) -> None:
        if self._watcher is not None:
            return  # one observer watches all folders below
        try:
            from watchdog.events import FileSystemEventHandler
            from watchdog.observers import Observer

            indexer = self

            class Handler(FileSystemEventHandler):
                def _handle(self, src: str) -> None:
                    p = Path(src)
                    if p.suffix.lower() not in SUPPORTED_SUFFIXES:
                        return
                    if p.name.startswith("."):
                        return
                    try:
                        st = p.stat()
                    except OSError:
                        return
                    if indexer.index.needs_index(str(p), st.st_size, st.st_mtime):
                        indexer.index.register_file(str(p), st.st_size, st.st_mtime)
                        indexer.nudge()

                def on_created(self, event):  # noqa: N802
                    if not event.is_directory:
                        self._handle(event.src_path)

                def on_modified(self, event):  # noqa: N802
                    if not event.is_directory:
                        self._handle(event.src_path)

                def on_moved(self, event):  # noqa: N802
                    if not event.is_directory:
                        self._handle(event.dest_path)

            observer = Observer()
            for f in self.index.list_folders():
                if Path(f).is_dir():
                    observer.schedule(Handler(), f, recursive=True)
            observer.start()
            self._watcher = observer
        except Exception:
            # No watcher on this system — periodic rescan still picks up
            # new files (every RESCAN_INTERVAL while running, on launch).
            self._watcher = None

    def _stop_watcher(self) -> None:
        if self._watcher is not None:
            try:
                self._watcher.stop()
                self._watcher.join(timeout=3)
            except Exception:
                pass
            self._watcher = None
