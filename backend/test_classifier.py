"""v1.0.2 tests: offline document classifier + SQLite migration/override.

Run: python3 backend/test_classifier.py
No OCR models, no network.
"""

from __future__ import annotations

import os
import sqlite3
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
os.environ["OCR_BY_MORI_DATA_DIR"] = tempfile.mkdtemp(prefix="ocr-cls-")

from ocr_by_mori import classifier  # noqa: E402
from ocr_by_mori.search_index import SearchIndex  # noqa: E402

SAMPLES = {
    "electricity_bill": (
        "شرکت توزیع نیروی برق استان قم\n"
        "شناسه قبض: ۱۲۳۴۵۶۷۸۹\nشناسه پرداخت: ۹۸۷۶۵۴۳۲۱\n"
        "مصرف برق این دوره: ۲۴۰ کیلووات ساعت\nمبلغ بهای برق: ۲۵۰۰۰۰ ریال"
    ),
    "utility_bill": (
        "شرکت آب و فاضلاب استان تهران\n"
        "شماره اشتراک آب: ۰۰۱۲۳۴۵۶\nقبض آب دوره دوم\nمبلغ قابل پرداخت ۱۲۰۰۰۰"
    ),
    "invoice": (
        "فاکتور فروش شماره فاکتور: ۵۴۳۲\nخریدار: شرکت الف\n"
        "فروشنده: بازرگانی ب\nشرح کالا تعداد فی\n"
        "جمع کل: ۱۲٬۰۰۰٬۰۰۰\nمالیات بر ارزش افزوده: ۱٬۰۸۰٬۰۰۰\nمبلغ قابل پرداخت: ۱۳٬۰۸۰٬۰۰۰"
    ),
    "contract": (
        "قرارداد پیمانکاری\nطرفین قرارداد: کارفرما و پیمانکار\n"
        "موضوع قرارداد: اجرای پروژه\nماده ۱ - مدت قرارداد یک سال\n"
        "تبصره ۱\nامضاء طرفین:"
    ),
    "bank_receipt": (
        "رسید انتقال وجه\nبانک ملت\nکارت به کارت\nشماره پیگیری: ۱۲۳۴۵۶\n"
        "شماره کارت مقصد: ۶۱۰۴۳۳۷۸۹۱۲۳۴۵۶۷\nشبا: IR120170000000123456789001"
    ),
}


def test_samples() -> None:
    for expected, text in SAMPLES.items():
        got = classifier.classify_text(text)
        assert got == expected, (expected, got, classifier.classify_scores(text))
        assert classifier.classify_pages(["", text, "صفحه دوم"]) == expected
    print("classifier samples ok")


def test_unrelated_and_empty() -> None:
    assert classifier.classify_text("") is None
    assert classifier.classify_text("یادداشت جلسه هفتگی تیم فنی") is None
    assert classifier.classify_pages([]) is None
    assert classifier.classify_pages(["   "]) is None
    print("classifier empty/unrelated ok")


def test_normalization() -> None:
    # Arabic yeh/kaf and ZWNJ variants still match.
    text = "شناسه‌ي قبض كيلووات"
    assert classifier.classify_text(text) == "electricity_bill", text
    print("classifier normalization ok")


def test_storage_and_override() -> None:
    tmp = Path(tempfile.mkdtemp())
    idx = SearchIndex(tmp / "index.db")
    fid = idx.register_file("/x.pdf", 10, 1.0)
    idx.store_indexed_text(fid, [SAMPLES["invoice"]])
    row = idx.file_row_by_id(fid)
    assert row["doc_type"] == "invoice", row
    assert not row["doc_type_manual"], row
    # Manual override sticks across re-index.
    row = idx.set_doc_type(fid, "contract")
    assert row["doc_type"] == "contract" and row["doc_type_manual"] == 1, row
    idx.store_indexed_text(fid, [SAMPLES["invoice"]])
    assert idx.file_row_by_id(fid)["doc_type"] == "contract"
    # Clearing sets manual=1 and NULL; backfill must not re-tag it.
    row = idx.set_doc_type(fid, "")
    assert row["doc_type"] is None and row["doc_type_manual"] == 1, row
    idx.backfill_doc_types()
    assert idx.file_row_by_id(fid)["doc_type"] is None
    # 'auto' hands it back to the classifier.
    row = idx.set_doc_type(fid, "auto")
    assert row["doc_type"] == "invoice" and row["doc_type_manual"] == 0, row
    try:
        idx.set_doc_type(fid, "bogus_type")
        raise AssertionError("unknown doc_type accepted")
    except ValueError:
        pass
    # list_files / search include doc_type.
    files = idx.list_files()
    assert files[0]["doc_type"] == "invoice", files[0]
    hits = idx.search("ارزش افزوده")
    assert hits and hits[0]["doc_type"] == "invoice", hits
    print("doc_type storage/override ok")


def test_old_index_migration_and_backfill() -> None:
    # Build a pre-v1.0.2 index: files table without doc_type columns.
    tmp = Path(tempfile.mkdtemp())
    db = tmp / "index.db"
    conn = sqlite3.connect(str(db))
    conn.executescript(
        """
        CREATE TABLE folders (id INTEGER PRIMARY KEY, path TEXT UNIQUE NOT NULL);
        CREATE TABLE files (
            id INTEGER PRIMARY KEY, path TEXT UNIQUE NOT NULL, title TEXT,
            size INTEGER, mtime REAL, sha1 TEXT, pages INTEGER DEFAULT 0,
            status TEXT DEFAULT 'pending', error TEXT, indexed_at TEXT,
            epub TEXT, html TEXT, searchable_pdf TEXT, text_file TEXT
        );
        CREATE TABLE page_text (
            file_id INTEGER NOT NULL, page INTEGER NOT NULL, text TEXT NOT NULL,
            label TEXT, layout BLOB, PRIMARY KEY (file_id, page)
        );
        CREATE TABLE search_history (
            query TEXT PRIMARY KEY, searched_at TEXT NOT NULL,
            result_count INTEGER NOT NULL DEFAULT 0
        );
        """
    )
    conn.execute(
        "INSERT INTO files (id, path, title, status, pages) VALUES "
        "(1, '/old.pdf', 'old', 'done', 1)"
    )
    conn.execute(
        "INSERT INTO page_text (file_id, page, text) VALUES (1, 1, ?)",
        (SAMPLES["bank_receipt"],),
    )
    conn.commit()
    conn.close()
    # Opening with the new code migrates in place, no reindex.
    idx = SearchIndex(db)
    cols = {r[1] for r in idx.conn.execute("PRAGMA table_info(files)")}
    assert "doc_type" in cols and "doc_type_manual" in cols, cols
    assert idx.file_row_by_id(1)["doc_type"] is None
    assert idx.backfill_doc_types() == 1
    assert idx.file_row_by_id(1)["doc_type"] == "bank_receipt"
    # Second pass is a cheap no-op.
    assert idx.backfill_doc_types() == 0
    print("old index migration + lazy backfill ok")


if __name__ == "__main__":
    test_samples()
    test_unrelated_and_empty()
    test_normalization()
    test_storage_and_override()
    test_old_index_migration_and_backfill()
    print("CLASSIFIER TESTS PASSED")
