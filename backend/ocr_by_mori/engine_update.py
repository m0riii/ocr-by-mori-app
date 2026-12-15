"""Full in-app Ketab OCR engine update (Settings → «موتور کتاب»).

Two parts, both downloaded into the writable user data dir:
  1. Models — reader + book ONNX from Hugging Face (iw4p/ketab-ocr),
     loaded preferentially over the bundled models.
  2. Package code — the ketab-ocr wheel from PyPI (pure-python only,
     sha256 verified against PyPI metadata), unzipped into
     app_data/engine/<version>/. At backend startup that folder is
     put first on sys.path (ahead of the PyInstaller bundle) and
     ketab_ocr is imported from there; the previous downloaded
     version is kept for rollback, and any import failure falls back
     to it, then to the bundled engine. Code therefore applies after
     an app restart (the UI offers «راه‌اندازی مجدد» like Telegram);
     models apply immediately via reload_models().

Safety: if the new package needs dependencies that are not already
bundled/installed, the update stops with a clear message instead of
installing code that would break at import time.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import sys
import urllib.error
import urllib.request
import zipfile
from pathlib import Path
from typing import Callable

from . import ENGINE_VERSION, MODEL_VERSION, applog
from .engine import installed_model_version, reload_models, user_model_dir
from .paths import app_data_dir, load_settings, save_settings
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


def _models_version(settings: dict) -> str:
    """Ketab version whose models were downloaded in-app ('' if never).

    Falls back to the legacy engine_version_installed key, which was
    written with exactly that meaning before this key existed.
    """
    return (
        settings.get("engine_models_version")
        or settings.get("engine_version_installed")
        or ""
    )


def _max_version(a: str, b: str) -> str:
    if not a:
        return b
    if not b:
        return a
    return a if is_newer(a, b) else b


# Engine code version actually imported by this backend process
# (downloaded package if activation succeeded, else the bundled one).
_ACTIVE_CODE_VERSION: str | None = None


def engine_code_dir(version: str | None = None) -> Path:
    """app_data/engine/ or app_data/engine/<version>/."""
    base = app_data_dir() / "engine"
    return base / version if version else base


def _installed_code_version(settings: dict) -> str:
    """Downloaded engine code on disk (may await a restart)."""
    version = settings.get("engine_code_version") or ""
    if version and (engine_code_dir(version) / "ketab_ocr").is_dir():
        return version
    return ""


def active_engine_version() -> str:
    """Engine code version this process runs (downloaded or bundled)."""
    return _ACTIVE_CODE_VERSION or ENGINE_VERSION


def activate_downloaded_engine() -> dict:
    """Startup: prefer downloaded ketab-ocr code over the bundle.

    Tries settings' engine_code_version, then the previous version
    (rollback), then silently keeps the bundled engine. Must run
    before anything imports ketab_ocr (engine.py imports it lazily).
    """
    global _ACTIVE_CODE_VERSION
    settings = load_settings()
    candidates = [
        settings.get("engine_code_version") or "",
        settings.get("engine_code_previous") or "",
    ]
    errors = []
    for version in candidates:
        if not version:
            continue
        folder = engine_code_dir(version)
        if not (folder / "ketab_ocr").is_dir():
            errors.append(f"{version}: پوشهٔ موتور پیدا نشد")
            continue
        try:
            sys.path.insert(0, str(folder))
            import ketab_ocr  # noqa: F401
            import ketab_ocr.book  # noqa: F401

            origin = str(getattr(ketab_ocr, "__file__", "") or "")
            if str(folder) not in origin:
                raise ImportError(f"ketab_ocr از جای دیگری لود شد: {origin}")
            _ACTIVE_CODE_VERSION = version
            if settings.get("engine_code_version") != version:
                # Rolled back to the previous working version.
                settings["engine_code_previous"] = settings.get(
                    "engine_code_version", ""
                )
                settings["engine_code_version"] = version
            if errors:
                settings["engine_code_error"] = "؛ ".join(errors)
            save_settings(settings)
            return {"active": version, "source": "downloaded"}
        except Exception as exc:  # noqa: BLE001 - fall back, never crash
            applog.exception(
                "engine", f"downloaded engine {version} failed to load", exc
            )
            errors.append(f"{version}: {exc}")
            if str(folder) in sys.path:
                sys.path.remove(str(folder))
            for name in [n for n in sys.modules if n == "ketab_ocr" or n.startswith("ketab_ocr.")]:
                del sys.modules[name]
    _ACTIVE_CODE_VERSION = ENGINE_VERSION
    if errors:
        settings["engine_code_error"] = "؛ ".join(errors)
        save_settings(settings)
    return {"active": ENGINE_VERSION, "source": "bundled", "errors": errors}


def engine_info() -> dict:
    settings = load_settings()
    active = active_engine_version()
    installed = _installed_code_version(settings)
    models_version = _models_version(settings)
    return {
        # Active code (downloaded if present), what Settings shows.
        "engine_version": active,
        "active_engine_version": active,
        "installed_engine_version": installed,
        "bundled_engine_version": ENGINE_VERSION,
        "engine_models_version": models_version,
        "effective_engine_version": _max_version(active, installed),
        "restart_required": bool(
            installed and is_newer(installed, active)
        ),
        "engine_code_error": settings.get("engine_code_error") or "",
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
    # Compare the latest package against the newest code we already
    # have: running (active) or downloaded awaiting restart. Models
    # alone being current must NOT hide a code update (that was the
    # old loop: badge forever, code never arrived); equally, code
    # already downloaded must not be offered again.
    code_newer = bool(
        package_latest
        and is_newer(package_latest, info["effective_engine_version"])
    )
    package_newer = code_newer
    restart_required = bool(info.get("restart_required"))
    update_available = model_newer or package_newer
    if restart_required and not update_available:
        text = (
            f"موتور {fa(info['installed_engine_version'])} دانلود شده است؛ "
            "برای اعمال، برنامه را دوباره راه‌اندازی کنید."
        )
    elif model_newer and package_newer:
        text = (
            f"نسخهٔ جدید موتور Ketab OCR ({fa(package_latest)}) و مدل "
            f"{fa(reader_latest)} منتشر شده است؛ با «آپدیت موتور» هر دو "
            "دانلود می‌شوند."
        )
    elif package_newer:
        text = (
            f"نسخهٔ جدید موتور Ketab OCR ({fa(package_latest)}) منتشر شده "
            "است؛ با «آپدیت موتور» کد و مدل‌ها دانلود می‌شوند."
        )
    elif model_newer:
        text = (
            f"مدل جدید موتور ({fa(reader_latest)}) منتشر شده است؛ "
            "با «آپدیت موتور» دانلود می‌شود."
        )
    else:
        text = "موتور به‌روز است ✓"
    return {
        **info,
        "offline": False,
        "package_latest": package_latest,
        "reader_latest": reader_latest,
        "model_newer": model_newer,
        "package_newer": package_newer,
        "code_newer": code_newer,
        "models_up_to_date": not update_available,
        "code_update_with_next_app": False,
        "restart_required": restart_required,
        "update_available": update_available,
        "text": text,
    }


# Dependencies already inside the frozen backend (ocr_backend.spec
# hidden imports + requirements.txt). A new ketab-ocr needing anything
# beyond these (and what is importable) is refused clearly.
_BUNDLED_DEPS = {
    "ketab-ocr", "watchdog", "onnxruntime", "opencv-python",
    "opencv-python-headless", "pypdfium2", "pillow", "numpy",
    "huggingface-hub", "pyclipper", "lxml", "pikepdf", "packaging",
    "pyyaml", "requests", "tqdm", "filelock", "fsspec", "typing-extensions",
}


def _norm_dep(name: str) -> str:
    return re.sub(r"[-_.]+", "-", name.strip().lower())


def missing_dependencies(requires_dist: list[str] | None) -> list[str]:
    """Requirements we cannot satisfy from the bundled environment."""
    missing = []
    for req in requires_dist or []:
        # Skip extras-only requirements (marker mentions extra ==).
        if ";" in req and "extra" in req.split(";", 1)[1]:
            continue
        m = re.match(r"\s*([A-Za-z0-9_.-]+)", req)
        if not m:
            continue
        name = _norm_dep(m.group(1))
        if name in _BUNDLED_DEPS:
            continue
        try:
            from importlib.metadata import version as _dist_version

            _dist_version(name)
            continue
        except Exception:
            pass
        missing.append(m.group(1))
    return missing


def _pick_wheel(pypi: dict, version: str) -> dict | None:
    """Pure-python wheel entry from PyPI JSON (urls for latest)."""
    for entry in pypi.get("urls") or []:
        filename = entry.get("filename") or ""
        if entry.get("packagetype") != "bdist_wheel":
            continue
        if filename.endswith("-none-any.whl"):
            return entry
    return None


def _safe_unzip(zip_path: Path, dest: Path) -> None:
    dest.mkdir(parents=True, exist_ok=True)
    root = dest.resolve()
    with zipfile.ZipFile(zip_path) as zf:
        for member in zf.infolist():
            target = (dest / member.filename).resolve()
            if root not in target.parents and target != root:
                raise ValueError(f"فایل ناامن در بستهٔ موتور: {member.filename}")
        zf.extractall(dest)


def _verify_package(folder: Path, version: str) -> None:
    """Structure + syntax check of the downloaded package (no import:
    importing here would pollute this process with the new code while
    the old models are loaded; real import happens at next startup
    with rollback)."""
    pkg = folder / "ketab_ocr"
    if not (pkg / "__init__.py").exists():
        raise ValueError("بستهٔ موتور ناقص است (ketab_ocr پیدا نشد).")
    if not ((pkg / "book" / "__init__.py").exists() or (pkg / "book.py").exists()):
        raise ValueError("بستهٔ موتور ناقص است (ketab_ocr.book پیدا نشد).")
    metas = list(folder.glob("ketab_ocr-*.dist-info/METADATA"))
    if metas:
        head = metas[0].read_text(encoding="utf-8", errors="ignore")[:2000]
        m = re.search(r"^Version:\s*(.+)$", head, re.M)
        if m and m.group(1).strip() != version:
            raise ValueError(
                f"نسخهٔ بستهٔ دانلودشده ({m.group(1).strip()}) با "
                f"نسخهٔ اعلام‌شده ({version}) یکی نیست."
            )
    for py in pkg.rglob("*.py"):
        compile(py.read_text(encoding="utf-8"), str(py), "exec")


def install_engine_code(pypi: dict, version: str, progress_cb=None) -> Path:
    """Download + verify + install the ketab-ocr wheel for `version`
    into app_data/engine/<version>/, keeping the previous version."""
    missing = missing_dependencies((pypi.get("info") or {}).get("requires_dist"))
    if missing:
        raise ValueError(
            "نسخهٔ جدید موتور به کتابخانه‌هایی نیاز دارد که داخل برنامه "
            "نیستند (" + "، ".join(missing) + ")؛ برای اینکه برنامه خراب "
            "نشود آپدیت کد انجام نشد و با نسخهٔ بعدی برنامه می‌آید."
        )
    wheel = _pick_wheel(pypi, version)
    if not wheel or not wheel.get("url"):
        raise ValueError(
            "نسخهٔ قابل‌نصب داخل برنامه برای موتور جدید پیدا نشد؛ "
            "با نسخهٔ بعدی برنامه می‌آید."
        )
    base = engine_code_dir()
    base.mkdir(parents=True, exist_ok=True)
    staging = base / f".staging-{version}"
    if staging.exists():
        shutil.rmtree(staging, ignore_errors=True)
    staging.mkdir(parents=True)
    try:
        wheel_path = staging / (wheel.get("filename") or f"ketab_ocr-{version}.whl")
        _download(wheel["url"], wheel_path, progress_cb=progress_cb)
        expected = ((wheel.get("digests") or {}).get("sha256") or "").lower()
        if expected:
            digest = hashlib.sha256(wheel_path.read_bytes()).hexdigest()
            if digest != expected:
                raise ValueError("فایل موتور دانلودشده سالم نیست (هش نمی‌خواند).")
        unpacked = staging / "pkg"
        _safe_unzip(wheel_path, unpacked)
        _verify_package(unpacked, version)
        dest = engine_code_dir(version)
        if dest.exists():
            shutil.rmtree(dest)
        shutil.move(str(unpacked), str(dest))
    finally:
        shutil.rmtree(staging, ignore_errors=True)

    settings = load_settings()
    previous = _installed_code_version(settings) or active_engine_version()
    if previous != version:
        settings["engine_code_previous"] = (
            previous if (engine_code_dir(previous) / "ketab_ocr").is_dir() else ""
        )
    settings["engine_code_version"] = version
    settings["engine_code_error"] = ""
    save_settings(settings)
    # Prune older downloaded versions, keep current + previous.
    keep = {version, settings.get("engine_code_previous") or ""}
    for child in base.iterdir():
        if child.is_dir() and child.name not in keep and not child.name.startswith("."):
            shutil.rmtree(child, ignore_errors=True)
    return engine_code_dir(version)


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
    """Full engine update: new ketab-ocr code (wheel → app_data/engine,
    applies on restart) + latest reader/book models (apply now).

    Raises on failure (nothing half-installed: staging folders first,
    previous code version kept for rollback).
    """
    check = check_engine_update()
    applog.info(
        "engine",
        f"engine update check offline={check.get('offline')} "
        f"package_latest={check.get('package_latest')} "
        f"reader_latest={check.get('reader_latest')}",
    )
    if check.get("offline"):
        applog.error("engine", "engine update failed: offline")
        raise ValueError("بررسی آپدیت موتور ناموفق بود (آفلاین).")
    code_installed = ""
    if check.get("package_newer") and check.get("package_latest"):
        pypi = _get_json(PYPI_URL)
        if not pypi:
            raise ValueError("بررسی آپدیت موتور ناموفق بود (آفلاین).")
        install_engine_code(
            pypi, check["package_latest"], progress_cb=progress_cb
        )
        code_installed = check["package_latest"]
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
    except Exception as exc:
        applog.exception("engine", "engine model download failed", exc)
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
        # Remember which package version these models belong to, so
        # the next check knows they are already up to date.
        settings["engine_models_version"] = check["package_latest"]
        settings["engine_version_installed"] = check["package_latest"]
    save_settings(settings)
    reload_models()

    applog.info(
        "engine",
        f"engine update done code_installed={code_installed or '-'} "
        f"reader={reader}",
    )
    info = engine_info()
    if code_installed:
        text = (
            f"موتور کتاب به نسخهٔ {fa(code_installed)} آپدیت شد ✓ "
            "برای اعمال، برنامه را دوباره راه‌اندازی کنید."
        )
    else:
        text = f"موتور کتاب به مدل {fa(reader)} آپدیت شد ✓"
    return {
        **info,
        "reader_latest": reader,
        "package_latest": check.get("package_latest"),
        "code_installed": code_installed,
        "code_update_with_next_app": False,
        "restart_required": bool(info.get("restart_required")),
        "update_available": False,
        "reloaded": True,
        "text": text,
    }
