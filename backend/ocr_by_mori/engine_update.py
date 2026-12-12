"""In-app Ketab OCR engine update (Settings → «موتور کتاب»).

What can honestly be updated inside the frozen app: the ONNX models.
A newer reader (models/vNN.onnx) and the book models are downloaded
from Hugging Face (iw4p/ketab-ocr) into the writable user data dir,
recorded in settings, and loaded preferentially over the bundled
models; reload_models() makes them take effect without restarting.

What cannot: the ketab-ocr *package code* inside the PyInstaller exe.
If PyPI has a newer ketab-ocr than the bundled ENGINE_VERSION, the
model download still happens (reader bumps are model-only), but the
result plainly says the full engine code update ships with the next
app release. Nothing here fakes a code update.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import urllib.error
import urllib.request
from pathlib import Path
from typing import Callable

from . import ENGINE_VERSION, MODEL_VERSION
from .engine import installed_model_version, reload_models, user_model_dir
from .paths import load_settings, save_settings
from .updater import bundled_engine_version, is_newer

# Overridable for tests (local stub server).
PYPI_URL = os.environ.get(
    "OCR_ENGINE_PYPI_URL", "https://pypi.org/pypi/ketab-ocr/json"
)
HF_API_URL = os.environ.get(
    "OCR_ENGINE_HF_API_URL", "https://huggingface.co/api/models/iw4p/ketab-ocr"
)
HF_RESOLVE_BASE = os.environ.get(
    "OCR_ENGINE_HF_BASE", "https://huggingface.co/iw4p/ketab-ocr/resolve/main"
)
TIMEOUT = 15
BOOK_MODELS = (
    "book/lines.onnx",
    "book/layout.onnx",
    "book/couplets.onnx",
    "book/english.onnx",
    "book/tables.onnx",
)
FA_DIGITS = str.maketrans("0123456789", "۰۱۲۳۴۵۶۷۸۹")


def fa(value) -> str:
    return str(value).translate(FA_DIGITS)


def _get_json(url: str) -> dict | None:
    headers = {"User-Agent": "OCR-by-Mori"}
    try:
        req = urllib.request.Request(url, headers=headers)
        with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except Exception:
        return None


def latest_reader_version(siblings: list[dict]) -> str | None:
    """Highest models/vNN.onnx in the HF repo listing, e.g. 'v11'."""
    best: tuple[int, str] | None = None
    for sib in siblings or []:
        name = sib.get("rfilename") or ""
        m = re.fullmatch(r"models/v(\d+)\.onnx", name)
        if m:
            n = int(m.group(1))
            if best is None or n > best[0]:
                best = (n, f"v{n}")
    return best[1] if best else None


def _model_num(version: str) -> int:
    m = re.search(r"(\d+)", version or "")
    return int(m.group(1)) if m else 0


def engine_info() -> dict:
    settings = load_settings()
    return {
        "engine_version": settings.get("engine_version_installed")
        or bundled_engine_version(),
        "bundled_engine_version": ENGINE_VERSION,
        "model_version": installed_model_version(),
        "bundled_model_version": MODEL_VERSION,
        "user_model_dir": str(user_model_dir()),
        "update_available": False,
    }


def check_engine_update() -> dict:
    """PyPI package version + HF reader model vs what is installed."""
    info = engine_info()
    pypi = _get_json(PYPI_URL)
    hf = _get_json(HF_API_URL)
    if pypi is None and hf is None:
        return {
            **info,
            "offline": True,
            "text": "بررسی آپدیت موتور ناموفق بود (آفلاین).",
        }
    package_latest = None
    if pypi:
        package_latest = (pypi.get("info") or {}).get("version")
    reader_latest = latest_reader_version((hf or {}).get("siblings") or [])
    model_newer = bool(
        reader_latest
        and _model_num(reader_latest) > _model_num(info["model_version"])
    )
    package_newer = bool(
        package_latest and is_newer(package_latest, ENGINE_VERSION)
    )
    update_available = model_newer or package_newer
    if model_newer:
        text = (
            f"مدل جدید موتور ({fa(reader_latest)}) منتشر شده است؛ "
            "با «آپدیت موتور» دانلود می‌شود."
        )
    elif package_newer:
        text = (
            f"نسخهٔ جدید موتور Ketab OCR ({fa(package_latest)}) منتشر شده است؛ "
            "مدل‌ها با «آپدیت موتور» به‌روز می‌شوند."
        )
    else:
        text = "موتور به‌روز است ✓"
    if package_newer:
        text += (
            " توجه: کد کامل موتور جدید همراه نسخهٔ بعدی برنامه می‌آید؛"
            " اینجا فقط مدل‌ها آپدیت می‌شوند."
        )
    return {
        **info,
        "offline": False,
        "package_latest": package_latest,
        "reader_latest": reader_latest,
        "model_newer": model_newer,
        "package_newer": package_newer,
        "code_update_with_next_app": package_newer,
        "update_available": update_available,
        "text": text,
    }


def _download(url: str, dest: Path, progress_cb=None) -> None:
    req = urllib.request.Request(url, headers={"User-Agent": "OCR-by-Mori"})
    with urllib.request.urlopen(req, timeout=120) as resp:
        total = int(resp.headers.get("Content-Length") or 0)
        done = 0
        dest.parent.mkdir(parents=True, exist_ok=True)
        with open(dest, "wb") as fh:
            while True:
                chunk = resp.read(1024 * 256)
                if not chunk:
                    break
                fh.write(chunk)
                done += len(chunk)
                if progress_cb:
                    progress_cb(done, total)


def update_engine(progress_cb: Callable[[int, int], None] | None = None) -> dict:
    """Download the latest reader + book models into the user data dir,
    record versions in settings, reload models in-process.

    Raises on network/download failure (nothing half-installed: files
    land in a temp subfolder first and move into place at the end).
    """
    check = check_engine_update()
    if check.get("offline"):
        raise ValueError("بررسی آپدیت موتور ناموفق بود (آفلاین).")
    reader = check.get("reader_latest") or installed_model_version()
    files = [f"models/{reader}.onnx", *BOOK_MODELS]
    target = user_model_dir()
    staging = target / ".staging"
    if staging.exists():
        shutil.rmtree(staging, ignore_errors=True)
    staging.mkdir(parents=True, exist_ok=True)

    # Progress across all files: first ask sizes via the HF listing is
    # unreliable, so report per-file bytes against a running total of
    # what we have seen; the UI shows a percentage of the current file
    # stream. Simpler and honest: cumulative done / cumulative total
    # of files started so far.
    done_total = 0
    grand_total = 0

    def _progress_factory(base_done: int):
        state = {"total": 0}

        def _cb(done: int, total: int) -> None:
            nonlocal grand_total
            if total and state["total"] == 0:
                state["total"] = total
                grand_total += total
            if progress_cb:
                progress_cb(base_done + done, max(grand_total, base_done + done))

        return _cb

    try:
        for name in files:
            dest = staging / name
            _download(
                f"{HF_RESOLVE_BASE}/{name}",
                dest,
                progress_cb=_progress_factory(done_total),
            )
            done_total += dest.stat().st_size
    except Exception:
        shutil.rmtree(staging, ignore_errors=True)
        raise

    # Move into place (same filesystem), then drop the staging dir.
    for name in files:
        dest = target / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.move(str(staging / name), str(dest))
    shutil.rmtree(staging, ignore_errors=True)

    settings = load_settings()
    settings["model_version_installed"] = reader
    if check.get("package_latest"):
        settings["engine_version_installed"] = check["package_latest"]
    save_settings(settings)
    reload_models()

    text = f"موتور کتاب به مدل {fa(reader)} آپدیت شد ✓"
    if check.get("code_update_with_next_app"):
        text += (
            f" مدل‌ها به‌روز شدند؛ کد کامل موتور {fa(check['package_latest'])} "
            "همراه نسخهٔ بعدی برنامه می‌آید."
        )
    return {
        **engine_info(),
        "reader_latest": reader,
        "package_latest": check.get("package_latest"),
        "code_update_with_next_app": bool(check.get("code_update_with_next_app")),
        "update_available": False,
        "reloaded": True,
        "text": text,
    }
