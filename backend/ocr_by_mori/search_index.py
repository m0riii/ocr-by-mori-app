"""Local full-text search index (SQLite FTS5, fully offline).

Stores:
  - folders: source folders the user added.
  - files:   one row per indexed file (path, size/mtime/sha1 for change
             detection, status, output paths of app conversions).
  - page_text: the extracted text of every page (for the text viewer).
  - fts:     FTS5 virtual table (file_id, page, text) for fast search.

Persian notes: the FTS5 unicode61 tokenizer splits on ZWNJ, so query words
are split on ZWNJ too and AND-ed; Arabic yeh/kaf are normalised to Persian
forms in the *query* only, so stored snippets keep their original text.
"""

from __future__ import annotations

import hashlib
import re
import sqlite3
from pathlib import Path

from . import classifier
from .layout import decode_layout, encode_layout
from .paths import app_data_dir

SCHEMA = """
CREATE TABLE IF NOT EXISTS folders (
    id INTEGER PRIMARY KEY,
    path TEXT UNIQUE NOT NULL
);
CREATE TABLE IF NOT EXISTS files (
    id INTEGER PRIMARY KEY,
    path TEXT UNIQUE NOT NULL,
    title TEXT,
    size INTEGER,
    mtime REAL,
    sha1 TEXT,
    pages INTEGER DEFAULT 0,
    status TEXT DEFAULT 'pending',   -- pending | indexing | done | error
    error TEXT,
    indexed_at TEXT,
    epub TEXT,
    html TEXT,
    searchable_pdf TEXT,
    text_file TEXT,
    doc_type TEXT,                    -- v1.0.2 offline classifier tag (nullable)
    doc_type_manual INTEGER DEFAULT 0 -- 1 = user set/cleared it by hand
);
CREATE TABLE IF NOT EXISTS page_text (
    file_id INTEGER NOT NULL,
    page INTEGER NOT NULL,
    text TEXT NOT NULL,
    label TEXT,
    layout BLOB,
    PRIMARY KEY (file_id, page)
);
CREATE VIRTUAL TABLE IF NOT EXISTS fts USING fts5(
    file_id UNINDEXED,
    page UNINDEXED,
    text,
    tokenize='unicode61 remove_diacritics 1'
);
CREATE TABLE IF NOT EXISTS search_history (
    query TEXT PRIMARY KEY,
    searched_at TEXT NOT NULL,
    result_count INTEGER NOT NULL DEFAULT 0
);
"""

_YEH_KAF = str.maketrans({"ي": "ی", "ك": "ک", "ة": "ه"})


def _norm_query_word(word: str) -> str:
    return word.translate(_YEH_KAF).replace('"', "").strip().lstrip("#").strip()


def _query_words(query: str) -> list[str]:
    """Query -> words, with any leading '#' dropped (hashtag style:
    «#سند #دومان» searches سند AND دومان)."""
    words = []
    for w in re.split(r"\s+", query or ""):
        w = w.strip().lstrip("#").strip()
        if w:
            words.append(w)
    return words


def _word_group(word: str) -> str:
    """One query word -> FTS5 MATCH group.

    ZWNJ handling: PDFium drops U+200C when extracting embedded text, so
    a born-digital PDF indexes "زونکنآبی" as one token, while OCR output
    keeps the ZWNJ and the tokenizer splits it into "زونکن" + "آبی".
    Match both forms: (parts AND-ed) OR the joined word.
    """
    parts = [_norm_query_word(p) for p in word.split("\u200c")]
    parts = [p for p in parts if p]
    if not parts:
        return ""
    if len(parts) == 1:
        return f'"{parts[0]}"'
    joined = "".join(parts)
    anded = " AND ".join(f'"{p}"' for p in parts)
    return f'(({anded}) OR "{joined}")'


def build_match(query: str) -> str | None:
    """User query -> FTS5 MATCH expression (word groups AND-ed)."""
    groups = [_word_group(w) for w in _query_words(query)]
    groups = [g for g in groups if g]
    if not groups:
        return None
    return " AND ".join(groups)


class SearchIndex:
    def __init__(self, db_path: Path | None = None) -> None:
        self.db_path = db_path or (app_data_dir() / "index.db")
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self.conn = sqlite3.connect(str(self.db_path), check_same_thread=False)
        self.conn.row_factory = sqlite3.Row
        self.conn.executescript(SCHEMA)
        # v0.9.4: Excel sheet names live in page_text.label; add the
        # column to indexes created before it existed.
        cols = {
            r[1] for r in self.conn.execute("PRAGMA table_info(page_text)")
        }
        if "label" not in cols:
            self.conn.execute("ALTER TABLE page_text ADD COLUMN label TEXT")
        if "layout" not in cols:
            # v0.9.7 layout-preserving view; old rows stay NULL and
            # the viewer falls back to plain text (no forced reindex).
            self.conn.execute("ALTER TABLE page_text ADD COLUMN layout BLOB")
        # v1.0.2 offline document classifier: safe ALTER TABLE migration
        # for indexes created before the columns existed (never forces
        # a reindex; existing rows are backfilled lazily).
        fcols = {
            r[1] for r in self.conn.execute("PRAGMA table_info(files)")
        }
        if "doc_type" not in fcols:
            self.conn.execute("ALTER TABLE files ADD COLUMN doc_type TEXT")
        if "doc_type_manual" not in fcols:
            self.conn.execute(
                "ALTER TABLE files ADD COLUMN doc_type_manual INTEGER DEFAULT 0"
            )
        self.conn.execute("PRAGMA journal_mode=WAL")
        self.conn.commit()

    # ---------- folders ----------
    def add_folder(self, path: str) -> None:
        self.conn.execute(
            "INSERT OR IGNORE INTO folders (path) VALUES (?)", (path,)
        )
        self.conn.commit()

    def remove_folder(self, path: str) -> None:
        # Windows paths may be stored with either separator; match both.
        variants = {path, path.replace("\\", "/"), path.replace("/", "\\")}
        for v in variants:
            self.conn.execute("DELETE FROM folders WHERE path = ?", (v,))
            self.conn.execute(
                "DELETE FROM files WHERE path LIKE ?",
                (v.rstrip("/\\") + "/%",),
            )
            self.conn.execute(
                "DELETE FROM files WHERE path LIKE ?",
                (v.rstrip("/\\") + "\\%",),
            )
        self.conn.commit()
        self._vacuum_fts()

    def list_folders(self) -> list[str]:
        rows = self.conn.execute("SELECT path FROM folders ORDER BY path").fetchall()
        return [r["path"] for r in rows]

    # ---------- files ----------
    def file_row(self, path: str) -> dict | None:
        row = self.conn.execute(
            "SELECT * FROM files WHERE path = ?", (path,)
        ).fetchone()
        return dict(row) if row else None

    def needs_index(self, path: str, size: int, mtime: float) -> bool:
        row = self.file_row(path)
        if row is None:
            return True
        if row.get("status") != "done":
            return True
        return row.get("size") != size or row.get("mtime") != mtime

    def register_file(self, path: str, size: int, mtime: float, title: str | None = None) -> int:
        cur = self.conn.execute(
            """INSERT INTO files (path, title, size, mtime, status)
               VALUES (?, ?, ?, ?, 'pending')
               ON CONFLICT(path) DO UPDATE
               SET size=excluded.size, mtime=excluded.mtime,
                   title=COALESCE(excluded.title, files.title),
                   status='pending', error=NULL""",
            (path, title or Path(path).stem, size, mtime),
        )
        self.conn.commit()
        row = self.file_row(path)
        return row["id"]

    def set_status(self, file_id: int, status: str, error: str | None = None) -> None:
        self.conn.execute(
            "UPDATE files SET status=?, error=? WHERE id=?",
            (status, error, file_id),
        )
        self.conn.commit()

    def store_indexed_text(
        self,
        file_id: int,
        page_texts: list[str],
        *,
        sha1: str | None = None,
        outputs: dict | None = None,
        page_labels: list[str] | None = None,
        page_layouts: list | None = None,
    ) -> None:
        with self.conn:
            self.conn.execute("DELETE FROM fts WHERE file_id = ?", (file_id,))
            self.conn.execute(
                "DELETE FROM page_text WHERE file_id = ?", (file_id,)
            )
            for i, text in enumerate(page_texts, start=1):
                if not text.strip():
                    continue
                label = (
                    page_labels[i - 1]
                    if page_labels and i - 1 < len(page_labels)
                    else None
                )
                page_layout = (
                    page_layouts[i - 1]
                    if page_layouts and i - 1 < len(page_layouts)
                    else None
                )
                self.conn.execute(
                    "INSERT INTO page_text (file_id, page, text, label, layout) "
                    "VALUES (?, ?, ?, ?, ?)",
                    (file_id, i, text, label, encode_layout(page_layout)),
                )
                self.conn.execute(
                    "INSERT INTO fts (file_id, page, text) VALUES (?, ?, ?)",
                    (file_id, i, text),
                )
            self.conn.execute(
                """UPDATE files SET status='done', pages=?, indexed_at=datetime('now'),
                       sha1=COALESCE(?, sha1),
                       epub=COALESCE(?, epub), html=COALESCE(?, html),
                       searchable_pdf=COALESCE(?, searchable_pdf),
                       text_file=COALESCE(?, text_file)
                   WHERE id=?""",
                (
                    len(page_texts),
                    sha1,
                    (outputs or {}).get("epub"),
                    (outputs or {}).get("html"),
                    (outputs or {}).get("searchable_pdf"),
                    (outputs or {}).get("text_file"),
                    file_id,
                ),
            )
            # v1.0.2: auto-tag newly indexed text unless the user chose
            # the tag by hand (manual override always wins).
            row = self.conn.execute(
                "SELECT doc_type_manual FROM files WHERE id=?", (file_id,)
            ).fetchone()
            if not (row and row[0]):
                self.conn.execute(
                    "UPDATE files SET doc_type=? WHERE id=?",
                    (classifier.classify_pages(page_texts), file_id),
                )

    # ---------- offline document classifier (v1.0.2) ----------
    def set_doc_type(self, file_id: int, doc_type: str | None) -> dict | None:
        """User override: a known code, empty/None to clear, or 'auto'
        to hand the file back to the automatic classifier."""
        value = (doc_type or "").strip()
        if value == "auto":
            pages = [
                r["text"]
                for r in self.conn.execute(
                    "SELECT text FROM page_text WHERE file_id=? "
                    "ORDER BY page LIMIT 5",
                    (file_id,),
                ).fetchall()
            ]
            self.conn.execute(
                "UPDATE files SET doc_type=?, doc_type_manual=0 WHERE id=?",
                (classifier.classify_pages(pages), file_id),
            )
        else:
            if value and value not in classifier.DOC_TYPES:
                raise ValueError(f"unknown doc_type: {value}")
            self.conn.execute(
                "UPDATE files SET doc_type=?, doc_type_manual=1 WHERE id=?",
                (value or None, file_id),
            )
        self.conn.commit()
        return self.file_row_by_id(file_id)

    def file_row_by_id(self, file_id: int) -> dict | None:
        row = self.conn.execute(
            "SELECT * FROM files WHERE id=?", (file_id,)
        ).fetchone()
        return dict(row) if row else None

    def backfill_doc_types(self, limit: int = 2000) -> int:
        """Lazy one-time pass over old rows: classify done files whose
        doc_type is still NULL (rows the user cleared are skipped
        because their doc_type_manual=1). Returns newly tagged count."""
        rows = self.conn.execute(
            "SELECT id FROM files WHERE status='done' AND doc_type IS NULL "
            "AND COALESCE(doc_type_manual, 0)=0 ORDER BY id LIMIT ?",
            (limit,),
        ).fetchall()
        updated = 0
        for r in rows:
            pages = [
                p["text"]
                for p in self.conn.execute(
                    "SELECT text FROM page_text WHERE file_id=? "
                    "ORDER BY page LIMIT 5",
                    (r["id"],),
                ).fetchall()
            ]
            doc_type = classifier.classify_pages(pages)
            if not doc_type:
                continue
            self.conn.execute(
                "UPDATE files SET doc_type=? WHERE id=? AND doc_type IS NULL",
                (doc_type, r["id"]),
            )
            updated += 1
        if updated:
            self.conn.commit()
        return updated

    def _vacuum_fts(self) -> None:
        # Drop FTS rows whose file row is gone (keeps the index small).
        self.conn.execute(
            "DELETE FROM fts WHERE file_id NOT IN (SELECT id FROM files)"
        )
        self.conn.execute(
            "DELETE FROM page_text WHERE file_id NOT IN (SELECT id FROM files)"
        )
        self.conn.commit()

    def remove_file(self, file_id: int) -> None:
        with self.conn:
            self.conn.execute("DELETE FROM fts WHERE file_id = ?", (file_id,))
            self.conn.execute(
                "DELETE FROM page_text WHERE file_id = ?", (file_id,)
            )
            self.conn.execute("DELETE FROM files WHERE id = ?", (file_id,))

    # ---------- stats / listing ----------
    def stats(self) -> dict:
        row = self.conn.execute(
            "SELECT COUNT(*) AS total, "
            "SUM(CASE WHEN status='done' THEN 1 ELSE 0 END) AS done, "
            "SUM(CASE WHEN status='pending' THEN 1 ELSE 0 END) AS pending "
            "FROM files"
        ).fetchone()
        return {
            "total": row["total"] or 0,
            "done": row["done"] or 0,
            "pending": row["pending"] or 0,
        }

    def list_files(self, limit: int = 500) -> list[dict]:
        rows = self.conn.execute(
            "SELECT * FROM files ORDER BY indexed_at DESC NULLS LAST, path LIMIT ?",
            (limit,),
        ).fetchall()
        return [dict(r) for r in rows]

    def get_file_text(self, file_id: int) -> list[dict]:
        rows = self.conn.execute(
            "SELECT page, text, label, layout FROM page_text "
            "WHERE file_id=? ORDER BY page",
            (file_id,),
        ).fetchall()
        out = []
        for r in rows:
            d = dict(r)
            d["layout"] = decode_layout(d.pop("layout", None))
            out.append(d)
        return out

    def get_page_layout(self, file_id: int, page: int) -> dict | None:
        row = self.conn.execute(
            "SELECT layout FROM page_text WHERE file_id=? AND page=?",
            (file_id, page),
        ).fetchone()
        return decode_layout(row["layout"]) if row else None

    def set_page_layout(self, file_id: int, page: int, layout) -> None:
        """Cache one backfilled page layout (text/FTS untouched)."""
        if not layout:
            return
        with self.conn:
            self.conn.execute(
                "UPDATE page_text SET layout=? WHERE file_id=? AND page=?",
                (encode_layout(layout), file_id, page),
            )

    def set_page_layouts(self, file_id: int, layouts: list) -> None:
        """Backfill layout BLOBs for an old index (v0.9.7 lazy
        backfill on open; text/FTS untouched)."""
        with self.conn:
            for i, lay in enumerate(layouts, start=1):
                if lay:
                    self.conn.execute(
                        "UPDATE page_text SET layout=? "
                        "WHERE file_id=? AND page=? AND layout IS NULL",
                        (encode_layout(lay), file_id, i),
                    )

    # ---------- search history (v0.4) ----------
    def record_search(self, query: str, result_count: int) -> None:
        """Record a search term. Re-searching moves it to the front
        (delete + re-insert gives it a fresh rowid) instead of
        duplicating it."""
        q = (query or "").strip()
        if not q:
            return
        with self.conn:
            self.conn.execute(
                "DELETE FROM search_history WHERE query = ?", (q,)
            )
            self.conn.execute(
                "INSERT INTO search_history (query, searched_at, result_count)"
                " VALUES (?, datetime('now'), ?)",
                (q, result_count),
            )

    def list_history(self, limit: int = 8) -> list[dict]:
        """Past search terms, latest first (cap ~8)."""
        rows = self.conn.execute(
            "SELECT query, searched_at, result_count FROM search_history "
            "ORDER BY rowid DESC LIMIT ?",
            (limit,),
        ).fetchall()
        return [dict(r) for r in rows]

    def clear_history(self) -> None:
        self.conn.execute("DELETE FROM search_history")
        self.conn.commit()

    # ---------- search ----------
    def search(self, query: str, limit: int = 100) -> list[dict]:
        """Multi-keyword search («سند دومان» or «#سند #دومان»).

        First page-level AND: all words on the same page, ranked.
        If that finds nothing and there are 2+ words, fall back to
        file-level AND: files containing every word somewhere, returning
        their pages that contain at least one word, ranked.
        Results carry match_scope 'page' | 'file' (same shape either way).
        """
        match = build_match(query)
        if not match:
            return []
        sql = """
            SELECT f.id AS file_id, f.path, f.title, f.pages, f.doc_type, s.page,
                   pt.label AS sheet_label,
                   snippet(fts, 2, char(1), char(2), '…', 16) AS snippet
            FROM fts s JOIN files f ON f.id = s.file_id
            LEFT JOIN page_text pt
              ON pt.file_id = s.file_id AND pt.page = s.page
            WHERE fts MATCH ?
            ORDER BY rank
            LIMIT ?
        """
        rows = self.conn.execute(sql, (match, limit)).fetchall()
        results = [dict(r, match_scope="page") for r in rows]
        if results:
            return results

        words = _query_words(query)
        if len(words) >= 2:
            return self._search_file_level(words, limit)
        if len(words) == 1:
            # Fallback: prefix search on a single word (partial typing).
            term = _norm_query_word(words[0]).replace("\u200c", "")
            if term:
                rows = self.conn.execute(sql, (f'"{term}"*', limit)).fetchall()
                results = [dict(r, match_scope="page") for r in rows]
        return results

    def _search_file_level(self, words: list[str], limit: int) -> list[dict]:
        groups = [g for g in (_word_group(w) for w in words) if g]
        if len(groups) < 2:
            return []
        # Files containing every word (anywhere in the file).
        file_ids: set[int] | None = None
        for group in groups:
            rows = self.conn.execute(
                "SELECT DISTINCT file_id FROM fts WHERE fts MATCH ?",
                (group,),
            ).fetchall()
            ids = {r["file_id"] for r in rows}
            file_ids = ids if file_ids is None else file_ids & ids
            if not file_ids:
                return []
        placeholders = ",".join("?" * len(file_ids))
        match_any = " OR ".join(f"({g})" for g in groups)
        sql = f"""
            SELECT f.id AS file_id, f.path, f.title, f.pages, f.doc_type, s.page,
                   pt.label AS sheet_label,
                   snippet(fts, 2, char(1), char(2), '…', 16) AS snippet
            FROM fts s JOIN files f ON f.id = s.file_id
            LEFT JOIN page_text pt
              ON pt.file_id = s.file_id AND pt.page = s.page
            WHERE fts MATCH ? AND s.file_id IN ({placeholders})
            ORDER BY rank
            LIMIT ?
        """
        rows = self.conn.execute(
            sql, (match_any, *sorted(file_ids), limit)
        ).fetchall()
        return [dict(r, match_scope="file") for r in rows]


def sha1_of(path: str | Path, limit_mb: int = 512) -> str | None:
    """SHA-1 of a file (read in chunks; None on error)."""
    h = hashlib.sha1()
    try:
        with open(path, "rb") as fh:
            while True:
                chunk = fh.read(1024 * 1024)
                if not chunk:
                    break
                h.update(chunk)
        return h.hexdigest()
    except Exception:
        return None
