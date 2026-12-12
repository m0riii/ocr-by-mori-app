"""Local archive of converted books (JSON store in the app data dir)."""

from __future__ import annotations

import uuid
from datetime import datetime

from .paths import _load_json, _save_json, app_data_dir


def _path():
    return app_data_dir() / "archive.json"


def load_archive() -> list[dict]:
    data = _load_json(_path(), {"books": []})
    books = data.get("books", [])
    return books if isinstance(books, list) else []


def save_archive(books: list[dict]) -> None:
    _save_json(_path(), {"books": books})


def add_book(
    *,
    title: str,
    source: str,
    pages: int,
    out_dir: str,
    epub: str | None,
    html: str | None,
    searchable_pdf: str | None,
    text_file: str | None,
) -> dict:
    books = load_archive()
    entry = {
        "id": uuid.uuid4().hex,
        "title": title,
        "source": source,
        "pages": pages,
        "date": datetime.now().isoformat(timespec="seconds"),
        "out_dir": out_dir,
        "epub": epub,
        "html": html,
        "searchable_pdf": searchable_pdf,
        "text_file": text_file,
    }
    books.insert(0, entry)  # newest first
    save_archive(books)
    return entry


def remove_book(book_id: str) -> None:
    books = [b for b in load_archive() if b.get("id") != book_id]
    save_archive(books)


def remove_by_source(source: str) -> None:
    books = [b for b in load_archive() if b.get("source") != source]
    save_archive(books)


def search_books(query: str) -> list[dict]:
    books = load_archive()
    q = (query or "").strip()
    if not q:
        return books
    return [b for b in books if q in (b.get("title") or "")]
