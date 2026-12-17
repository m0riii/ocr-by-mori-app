"""Ketab OCR engine wrapper: load models (bundled or downloaded once),
convert a PDF / page images, and write the outputs next to the source file.

Outputs (like Barg): EPUB 3 + HTML + searchable PDF (+ plain text file for
the app's "copy text" action), saved next to the source PDF.
"""

from __future__ import annotations

import datetime
import shutil
import tempfile
import threading
from pathlib import Path
from typing import Callable

from . import layout as layout_mod
from .paths import app_data_dir, load_settings, resource_base

MODEL_FILES = (
    "models/v10.onnx",
    "book/lines.onnx",
    "book/layout.onnx",
    "book/couplets.onnx",
    "book/english.onnx",
    "book/tables.onnx",
)

_models = None

# pdfium is NOT thread-safe: concurrent PdfDocument use (indexer +
# page previews) can hang a thread forever. Serialize all direct
# pdfium calls through this lock.
PDFIUM_LOCK = threading.RLock()


def _model_files_for(version: str) -> tuple[str, ...]:
    return tuple(
        f"models/{version}.onnx" if f.startswith("models/") else f
        for f in MODEL_FILES
    )


def installed_model_version() -> str:
    """Reader model version to load: the one downloaded by the in-app
    engine update (settings), else the bundled MODEL_VERSION."""
    from . import MODEL_VERSION

    settings = load_settings()
    return settings.get("model_version_installed") or MODEL_VERSION


def user_model_dir() -> Path:
    """Writable model dir for in-app engine updates (never install dir)."""
    return app_data_dir() / "ketab_models"


def bundled_model_dir() -> Path | None:
    """Directory with the .onnx files to load, if present.

    The user-data dir (in-app engine update) wins over the models
    bundled next to the exe, so «آپدیت موتور» takes effect without
    touching the install folder.
    """
    version = installed_model_version()
    for base in (user_model_dir(), resource_base() / "ketab_models"):
        if all((base / f).exists() for f in _model_files_for(version)):
            return base
    return None


def reload_models() -> None:
    """Drop the cached models; the next conversion/indexing reloads
    them (after an in-app engine update) without restarting the app."""
    global _models
    _models = None

# pdfium is NOT thread-safe: concurrent PdfDocument use (indexer +
# page previews) can hang a thread forever. Serialize all direct
# pdfium calls through this lock.
PDFIUM_LOCK = threading.RLock()


def load_models(status_cb: Callable[[str], None] | None = None):
    """Load (and cache) the Ketab OCR models.

    Prefers the bundled models; otherwise downloads them once from the
    Hugging Face Hub and caches them (needs internet that one time).
    """
    global _models
    if _models is not None:
        return _models
    from ketab_ocr.book import load_models as _load

    bundled = bundled_model_dir()
    if bundled is not None:
        if status_cb:
            status_cb("در حال آماده‌سازی موتور…")
        _models = _load(model_dir=bundled, version=installed_model_version())
    else:
        if status_cb:
            status_cb("در حال دانلود مدل‌ها (فقط بار اول)…")
        _models = _load()
    return _models


def count_pdf_pages(pdf_path: Path) -> int:
    try:
        import pypdfium2 as pdfium

        with PDFIUM_LOCK:
            pdf = pdfium.PdfDocument(str(pdf_path))
            try:
                return len(pdf)
            finally:
                pdf.close()
    except Exception:
        return 0


def _page_text(page) -> str:
    """Plain text of one analysed page, in reading order.

    Headings and footnotes are kept; running headers / page numbers are
    skipped (the engine already tags them, we just don't print them).
    """
    chunks: list[str] = []
    for line in page.in_order():
        role = str(getattr(line, "role", "")).lower()
        if "pagenum" in role or "page_number" in role or "header" in role:
            continue
        text = (line.text or "").strip()
        if not text:
            continue
        if getattr(line, "start", False) and chunks:
            chunks.append("")
        chunks.append(text)
    return "\n".join(chunks).strip()


def _plain_text(pages) -> str:
    """Plain text of the whole converted book."""
    return "\n\n".join(t for t in (_page_text(p) for p in pages) if t) + "\n"


def _embedded_texts(pdf_path: Path) -> list[str] | None:
    got = _embedded_pages(pdf_path)
    return got[0] if got else None


def _embedded_pages(pdf_path: Path):
    """(texts, layouts) for born-digital PDF, or None if scan."""
    """Embedded text per page, or None if any page is a scan / has no text.

    Born-digital PDFs (e.g. accounting exports) index in seconds this way,
    with no OCR model load at all.
    """
    import pypdfium2 as pdfium
    from pypdfium2 import raw as pdfium_c

    with PDFIUM_LOCK:
        return _embedded_pages_locked(pdfium, pdfium_c, pdf_path)


def _embedded_pages_locked(pdfium, pdfium_c, pdf_path: Path):
    doc = pdfium.PdfDocument(str(pdf_path))
    try:
        texts: list[str] = []
        layouts: list = []
        for i in range(len(doc)):
            page = doc[i]
            width, height = page.get_size()
            area = width * height
            is_scan = False
            try:
                for obj in page.get_objects(
                    filter=[pdfium_c.FPDF_PAGEOBJ_IMAGE], max_depth=3
                ):
                    x0, y0, x1, y1 = obj.get_bounds()
                    if (x1 - x0) * (y1 - y0) >= 0.8 * area:
                        is_scan = True
                        break
            except Exception:
                is_scan = False
            textpage = page.get_textpage()
            try:
                text = textpage.get_text_range() if not is_scan else ""
                page_layout = (
                    None if is_scan else _pdf_text_layout(textpage, width, height)
                )
            finally:
                textpage.close()
            if is_scan or len(text.strip()) <= 20:
                return None
            texts.append(text.strip())
            layouts.append(page_layout)
        return texts, layouts
    finally:
        doc.close()



def _pdf_text_layout(textpage, width: float, height: float):
    """Word boxes from PDFium char boxes. PDF origin is bottom-left,
    so y flips: top = height - box_top. Defensive: any API surprise
    returns None and the viewer falls back to plain text."""
    try:
        count = textpage.count_chars()
        words = []
        cur = None  # [x0,y0,x1,y1,text,line]
        line_id = 0
        prev_y = None
        for i in range(count):
            ch = textpage.get_text_range(i, 1)
            if not ch or ch.isspace():
                if cur:
                    words.append(cur); cur = None
                if ch == "\n":
                    line_id += 1
                continue
            left, bottom, right, top = textpage.get_charbox(i)
            x0, x1 = left / width, right / width
            y0, y1 = (height - top) / height, (height - bottom) / height
            if prev_y is not None and abs(y0 - prev_y) > 0.008:
                line_id += 1
                if cur:
                    words.append(cur); cur = None
            prev_y = y0
            # Large horizontal gap = column boundary: new item.
            # 0.04 merged neighbouring table cells into one item
            # (Astra review); 0.012 keeps cells apart.
            if cur and (x0 - cur[2] > 0.012 or cur[0] - x1 > 0.012):
                words.append(cur); cur = None
            if cur is None:
                cur = [x0, y0, x1, y1, ch, line_id]
            else:
                cur[0] = min(cur[0], x0); cur[2] = max(cur[2], x1)
                cur[1] = min(cur[1], y0); cur[3] = max(cur[3], y1)
                cur[4] += ch
        if cur:
            words.append(cur)
        items = [[w[0], w[1], w[2]-w[0], w[3]-w[1], w[4], w[5]] for w in words]
        return layout_mod.make_layout(items, width / height if height else 0.707)
    except Exception:
        return None


def embedded_page_layout(pdf_path: Path, page_no: int):
    """Layout for ONE born-digital PDF page, or None.

    Unlike _embedded_pages (indexing fast path), this does not
    reject the whole document because another page is a scan, and
    a full-page image does not disqualify a page that also carries
    a real text layer. Used by the viewer's per-page lazy backfill.
    """
    import pypdfium2 as pdfium

    with PDFIUM_LOCK:
        doc = pdfium.PdfDocument(str(pdf_path))
        try:
            if page_no < 1 or page_no > len(doc):
                return None
            page = doc[page_no - 1]
            width, height = page.get_size()
            textpage = page.get_textpage()
            try:
                if len(textpage.get_text_range().strip()) <= 20:
                    return None
                return _pdf_text_layout(textpage, width, height)
            finally:
                textpage.close()
        finally:
            doc.close()


def ocr_page_layout(src: Path, page_no: int):
    """Layout for ONE scanned page via Ketab (line boxes).

    Files indexed before v0.9.7 have no stored layout, and a scan
    has no embedded text to rebuild boxes from — the only honest
    source is re-running OCR on that single page. Ketab's convert
    accepts a 1-based page list for PDFs, so a huge binder costs
    one page, not a whole re-index.
    """
    from ketab_ocr.book import convert

    models = load_models()
    tmp = Path(tempfile.mkdtemp(prefix="ocr-by-mori-layout-"))
    try:
        pages = [page_no] if src.suffix.lower() == ".pdf" else None
        result = convert(src, tmp, title=src.stem, models=models, pages=pages)
        if not result.pages:
            return None
        return layout_mod.ketab_page_layout(result.pages[0])
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def page_layout(src: Path, page_no: int):
    """Best layout for one page: embedded text boxes when present,
    otherwise single-page OCR. Excel sheets use the synthetic grid."""
    src = Path(src)
    if src.suffix.lower() in EXCEL_SUFFIXES:
        _texts, _labels, layouts = _excel_texts(src)
        if 1 <= page_no <= len(layouts):
            return layouts[page_no - 1]
        return None
    if src.suffix.lower() == ".pdf":
        try:
            lay = embedded_page_layout(src, page_no)
        except Exception:
            lay = None
        if lay:
            return lay
    return ocr_page_layout(src, page_no)


EXCEL_SUFFIXES = {".xlsx", ".xlsm"}

# Safety caps for huge workbooks: accounting sheets are far below
# these; the cap only stops a pathological file eating all memory.
_EXCEL_MAX_ROWS_PER_SHEET = 200_000
_EXCEL_MAX_CELLS_PER_SHEET = 2_000_000


def _cell_text(value) -> str:
    """One Excel cell -> readable/searchable text ('' when empty)."""
    if value is None:
        return ""
    if isinstance(value, bool):
        return "TRUE" if value else "FALSE"
    if isinstance(value, datetime.datetime):
        # Midnight dates read as a plain date, not 2026-12-15 00:00:00.
        if value.time() == datetime.time.min:
            return value.date().isoformat()
        return value.strftime("%Y-%m-%d %H:%M")
    if isinstance(value, (datetime.date, datetime.time)):
        return value.isoformat()
    if isinstance(value, float):
        if value == int(value) and abs(value) < 1e15:
            return str(int(value))
        return repr(value)
    return str(value).strip()


def _excel_texts(
    src: Path,
    progress_cb: Callable[[int, int], None] | None = None,
    status_cb: Callable[[str], None] | None = None,
) -> tuple[list[str], list[str], list]:
    """Excel workbook -> (sheet texts, sheet names).

    Each sheet is one index 'page' (page number = sheet order).
    Text is ready-made in Excel, so no OCR: cells are read directly
    with openpyxl (read-only, cached formula values). Rows are
    joined with newlines, cells with ' | ' so the text viewer keeps
    the table readable. The sheet name heads its text, so searching
    the sheet name finds it too.
    """
    from openpyxl import load_workbook

    if status_cb:
        status_cb("در حال خواندن فایل اکسل…")
    wb = load_workbook(src, read_only=True, data_only=True)
    try:
        sheets = wb.worksheets
        total = len(sheets)
        if progress_cb:
            progress_cb(0, total)
        texts: list[str] = []
        labels: list[str] = []
        layouts: list = []
        for i, ws in enumerate(sheets, start=1):
            lines = [f"شیت: {ws.title}"]
            grid: list[list[str]] = []
            cells = 0
            for row_no, row in enumerate(ws.iter_rows(values_only=True)):
                if row_no >= _EXCEL_MAX_ROWS_PER_SHEET:
                    lines.append("… (ادامهٔ شیت به‌خاطر بزرگی ایندکس نشد)")
                    break
                values = [_cell_text(v) for v in row]
                cells += len(values)
                if cells > _EXCEL_MAX_CELLS_PER_SHEET:
                    lines.append("… (ادامهٔ شیت به‌خاطر بزرگی ایندکس نشد)")
                    break
                while values and not values[-1]:
                    values.pop()
                if any(values):
                    lines.append(" | ".join(values))
                    grid.append(values)
            texts.append("\n".join(lines))
            labels.append(ws.title)
            layouts.append(layout_mod.excel_layout(grid))
            if progress_cb:
                progress_cb(i, total)
        return texts, labels, layouts
    finally:
        wb.close()


def extract_texts(src, *, progress_cb=None, status_cb=None):
    texts, used_ocr, labels, _layouts = extract_with_layout(
        src, progress_cb=progress_cb, status_cb=status_cb
    )
    return texts, used_ocr, labels


def extract_with_layout(
    src: Path,
    *,
    progress_cb: Callable[[int, int], None] | None = None,
    status_cb: Callable[[str], None] | None = None,
):
    """Per-page plain text of a PDF / page image / Excel workbook.

    Returns (page_texts, used_ocr, page_labels). Born-digital PDFs
    take the fast embedded-text path (no model load); scans and
    images go through Ketab OCR; Excel sheets are read directly
    (one sheet = one page, page_labels = sheet names, else None).
    `used_ocr` tells the caller which path was taken.
    """
    src = Path(src)
    if src.suffix.lower() in EXCEL_SUFFIXES:
        texts, labels, layouts = _excel_texts(src, progress_cb, status_cb)
        return texts, False, labels, layouts

    from ketab_ocr.book import convert

    if src.suffix.lower() == ".pdf":
        try:
            embedded = _embedded_pages(src)
        except Exception:
            embedded = None
        if embedded is not None:
            if status_cb:
                status_cb("متن آمادهٔ فایل خوانده شد")
            texts, layouts = embedded
            return texts, False, None, layouts

    total = count_pdf_pages(src) if src.suffix.lower() == ".pdf" else 1
    if status_cb:
        status_cb("در حال آماده‌سازی موتور…")
    models = load_models(status_cb)
    if status_cb:
        status_cb("در حال خواندن صفحات…")
    if progress_cb:
        # Report 0/total up front so the UI shows the page count and
        # stage immediately instead of sitting on a bare 0%.
        progress_cb(0, total)

    def _progress(k: int, page) -> None:
        if progress_cb:
            progress_cb(k + 1, max(total, k + 1))

    tmp = Path(tempfile.mkdtemp(prefix="ocr-by-mori-"))
    try:
        result = convert(src, tmp, title=src.stem, models=models, progress=_progress)
        return (
            [_page_text(p) for p in result.pages],
            True,
            None,
            [layout_mod.ketab_page_layout(p) for p in result.pages],
        )
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def convert_book(
    src: Path,
    *,
    title: str | None = None,
    progress_cb: Callable[[int, int], None] | None = None,
    status_cb: Callable[[str], None] | None = None,
) -> dict:
    """Convert one PDF (or a page image) and return the output paths.

    progress_cb(done_pages, total_pages); status_cb(persian status text).
    Raises on failure (caller shows the message).
    """
    src = Path(src)
    if src.suffix.lower() in EXCEL_SUFFIXES:
        raise ValueError("فایل اکسل متن آماده دارد و نیازی به تبدیل ندارد.")
    from ketab_ocr.book import convert

    total = count_pdf_pages(src) if src.suffix.lower() == ".pdf" else 1
    if status_cb:
        status_cb("در حال آماده‌سازی موتور…")
    models = load_models(status_cb)

    if status_cb:
        status_cb("در حال خواندن صفحات…")
    if progress_cb:
        # Report 0/total up front so the UI shows the page count and
        # stage immediately instead of sitting on a bare 0%.
        progress_cb(0, total)

    def _progress(k: int, page) -> None:
        if progress_cb:
            progress_cb(k + 1, max(total, k + 1))

    tmp = Path(tempfile.mkdtemp(prefix="ocr-by-mori-"))
    try:
        result = convert(
            src,
            tmp,
            title=title or src.stem,
            models=models,
            progress=_progress,
        )
    except Exception:
        shutil.rmtree(tmp, ignore_errors=True)
        raise

    # Outputs live next to the source file, named after it (Barg-style).
    stem = src.stem
    out_dir = src.parent
    epub = out_dir / f"{stem}.epub"
    html = out_dir / f"{stem}.html"
    searchable = out_dir / f"{stem}.searchable.pdf"
    text_file = out_dir / f"{stem}.txt"

    shutil.copyfile(result.epub, epub)
    shutil.copyfile(result.html, html)
    searchable_path = None
    if result.searchable_pdf is not None and Path(result.searchable_pdf).exists():
        shutil.copyfile(result.searchable_pdf, searchable)
        searchable_path = str(searchable)

    text_file.write_text(_plain_text(result.pages), encoding="utf-8")
    page_texts = [_page_text(p) for p in result.pages]
    shutil.rmtree(tmp, ignore_errors=True)

    return {
        "title": title or src.stem,
        "source": str(src),
        "pages": len(result.pages),
        "out_dir": str(out_dir),
        "epub": str(epub),
        "html": str(html),
        "searchable_pdf": searchable_path,
        "text_file": str(text_file),
        "page_texts": page_texts,
        "page_layouts": [
            layout_mod.ketab_page_layout(p) for p in result.pages
        ],
    }
