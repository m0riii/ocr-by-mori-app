"""Staged in-app self-update for the Windows app.

Flow (Telegram-style, like the engine update):
  1. ``download_and_stage`` downloads the GitHub release zip into
     ``%APPDATA%\\OCR by Mori\\update\\<version>\\``, verifies its size /
     sha256 when the release metadata provides them, and safely
     extracts it there. Nothing in the install folder is touched.
  2. The UI then offers «راه‌اندازی مجدد» / «بعداً». On restart,
     ``launch_staged_install`` writes a PowerShell updater that waits
     for the app + backend processes to exit, swaps the staged payload
     into the install folder (keeping the previous install as a
     sibling ``.backup`` folder for rollback), relaunches the app and
     cleans the staging folder.
  3. If the user picks «بعداً», the staged update stays on disk and
     ``staged_status`` reports it on the next launch so the UI can
     prompt again.

Guards: only ``https://github.com/m0riii/ocr-by-mori-app/releases/
download/v<version>/...zip`` URLs, only versions newer than the
running app, zip-slip / symlink members rejected, and any failure
removes the partial download/extraction (no partial install). The
repo is currently private, so the release *check* may fail without a
token — that is reported honestly by ``updater.check_updates``; this
module only runs once a real asset URL is known.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

from . import APP_VERSION, REPO
from .paths import app_data_dir
from .updater import is_newer

APP_EXE = "OCR by Mori.exe"
BACKEND_EXE = "ocr-backend.exe"
_MAX_UNCOMPRESSED = 2 * 1024**3  # release zip is ~335 MB
_MAX_MEMBERS = 20000
_VERSION_RE = re.compile(r"^\d+(?:\.\d+){1,3}$")
# Hosts GitHub redirects release downloads to.
_REDIRECT_HOSTS = {
    "github.com",
    "release-assets.githubusercontent.com",
    "objects.githubusercontent.com",
}


class AppUpdateError(ValueError):
    """User-facing update failure (message is shown in Settings)."""


def update_root() -> Path:
    return app_data_dir() / "update"


def _clean_version(version: str) -> str:
    v = str(version or "").strip().lstrip("vV")
    if not _VERSION_RE.match(v):
        raise AppUpdateError(f"نسخهٔ نامعتبر: {version}")
    return v


def validate_release_url(url: str, version: str) -> str:
    """Only this repo's GitHub release zip for exactly ``version``."""
    v = _clean_version(version)
    parsed = urllib.parse.urlparse(str(url or ""))
    expected_prefix = f"/{REPO}/releases/download/v{v}/"
    if (
        parsed.scheme != "https"
        or parsed.hostname != "github.com"
        or not parsed.path.startswith(expected_prefix)
        or not parsed.path.lower().endswith(".zip")
        or ".." in parsed.path
    ):
        raise AppUpdateError(
            "لینک دانلود معتبر نیست؛ فقط نسخه‌های رسمی برنامه از GitHub نصب می‌شوند."
        )
    return url


def _manifest_path(version: str) -> Path:
    return update_root() / version / "manifest.json"


def _read_manifest(version: str) -> dict | None:
    try:
        data = json.loads(_manifest_path(version).read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else None
    except Exception:
        return None


def _payload_dir(version: str, manifest: dict) -> Path:
    rel = str(manifest.get("payload_rel") or ".")
    return (update_root() / version / rel).resolve()


def _staged_ok(version: str) -> dict | None:
    manifest = _read_manifest(version)
    if not manifest or str(manifest.get("version")) != version:
        return None
    payload = _payload_dir(version, manifest)
    # Payload must stay inside its staging folder and contain the app.
    try:
        payload.relative_to((update_root() / version).resolve())
    except ValueError:
        return None
    if not (payload / APP_EXE).is_file() or not (payload / BACKEND_EXE).is_file():
        return None
    return {
        "staged": True,
        "version": version,
        "staging_dir": str(update_root() / version),
        "payload_dir": str(payload),
        "restart_required": True,
    }


def staged_status(current_version: str = APP_VERSION) -> dict:
    """Newest staged update newer than the running app, if any.

    Staged folders for the running/older version (already applied or
    superseded) are cleaned up so «بعداً» never prompts forever.
    """
    root = update_root()
    best: dict | None = None
    if root.is_dir():
        for child in sorted(root.iterdir()):
            if not child.is_dir() or not _VERSION_RE.match(child.name):
                continue
            if not is_newer(child.name, current_version):
                shutil.rmtree(child, ignore_errors=True)
                continue
            info = _staged_ok(child.name)
            if info and (
                best is None or is_newer(info["version"], best["version"])
            ):
                best = info
    return best or {"staged": False, "version": None, "restart_required": False}


def _safe_extract(zip_path: Path, dest: Path) -> None:
    dest.mkdir(parents=True, exist_ok=True)
    dest_resolved = dest.resolve()
    total = 0
    with zipfile.ZipFile(zip_path) as zf:
        members = zf.infolist()
        if len(members) > _MAX_MEMBERS:
            raise AppUpdateError("فایل به‌روزرسانی معتبر نیست (تعداد فایل زیاد).")
        for info in members:
            name = info.filename.replace("\\", "/")
            if not name or name.endswith("/"):
                continue
            # Reject absolute paths, drive letters, traversal, symlinks.
            mode = (info.external_attr >> 16) & 0o170000
            if (
                name.startswith("/")
                or re.match(r"^[A-Za-z]:", name)
                or ".." in Path(name).parts
                or mode == 0o120000
            ):
                raise AppUpdateError("فایل به‌روزرسانی معتبر نیست (مسیر ناامن).")
            total += info.file_size
            if total > _MAX_UNCOMPRESSED:
                raise AppUpdateError("فایل به‌روزرسانی بیش از حد بزرگ است.")
            target = (dest_resolved / name).resolve()
            try:
                target.relative_to(dest_resolved)
            except ValueError:
                raise AppUpdateError(
                    "فایل به‌روزرسانی معتبر نیست (مسیر ناامن)."
                ) from None
            target.parent.mkdir(parents=True, exist_ok=True)
            with zf.open(info) as src, open(target, "wb") as out:
                shutil.copyfileobj(src, out, length=1024 * 256)


def _find_payload(extracted: Path) -> Path:
    """Folder holding both exes (release zip wraps them in
    «OCR by Mori/», but tolerate a flat zip too)."""
    candidates = [extracted, extracted / "OCR by Mori"]
    candidates += [p for p in extracted.iterdir() if p.is_dir()]
    for cand in candidates:
        if (cand / APP_EXE).is_file() and (cand / BACKEND_EXE).is_file():
            return cand
    raise AppUpdateError(
        "فایل به‌روزرسانی معتبر نیست؛ فایل‌های برنامه داخل آن پیدا نشد."
    )


def stage_zip_file(
    zip_path: Path,
    version: str,
    *,
    url: str = "",
    sha256: str = "",
) -> dict:
    """Extract an already-downloaded zip into update/<version>/.

    Atomic from the UI's point of view: extraction happens in a temp
    sibling and only replaces the staging folder once complete and
    validated; on failure the temp folder is removed.
    """
    v = _clean_version(version)
    root = update_root()
    root.mkdir(parents=True, exist_ok=True)
    tmp = root / f".{v}.tmp-{os.getpid()}"
    shutil.rmtree(tmp, ignore_errors=True)
    try:
        extracted = tmp / "extracted"
        _safe_extract(Path(zip_path), extracted)
        payload = _find_payload(extracted)
        manifest = {
            "version": v,
            "url": url,
            "sha256": sha256,
            "payload_rel": str(payload.relative_to(tmp)),
            "staged_at": time.strftime("%Y-%m-%dT%H:%M:%S"),
        }
        (tmp / "manifest.json").write_text(
            json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        final = root / v
        shutil.rmtree(final, ignore_errors=True)
        tmp.replace(final)
    except BaseException:
        shutil.rmtree(tmp, ignore_errors=True)
        raise
    info = _staged_ok(v)
    if info is None:  # pragma: no cover - validated above
        raise AppUpdateError("آماده‌سازی به‌روزرسانی ناموفق بود.")
    return info


def _normalise_sha256(value: str | None) -> str:
    text = str(value or "").strip().lower()
    if text.startswith("sha256:"):
        text = text[len("sha256:") :]
    return text if re.fullmatch(r"[0-9a-f]{64}", text) else ""


def download_and_stage(
    url: str,
    version: str,
    *,
    expected_size: int | None = None,
    sha256: str | None = None,
    progress_cb=None,
    opener=None,
) -> dict:
    """Download the release zip with progress, verify, and stage it.

    ``opener`` is injectable for local tests (no network). Progress
    callback receives (done_bytes, total_bytes).
    """
    v = _clean_version(version)
    if not is_newer(v, APP_VERSION):
        raise AppUpdateError("این نسخه از نسخهٔ فعلی برنامه جدیدتر نیست.")
    validate_release_url(url, v)
    existing = _staged_ok(v)
    if existing:
        return existing
    expected_sha = _normalise_sha256(sha256)
    root = update_root()
    root.mkdir(parents=True, exist_ok=True)
    part = root / f".{v}.zip.part"
    part.unlink(missing_ok=True)
    digest = hashlib.sha256()
    done = 0
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "OCR-by-Mori"})
        open_fn = opener or urllib.request.urlopen
        with open_fn(req, timeout=120) as resp:
            final_url = resp.geturl() if hasattr(resp, "geturl") else ""
            if final_url:
                host = urllib.parse.urlparse(final_url).hostname
                if host not in _REDIRECT_HOSTS:
                    raise AppUpdateError("لینک دانلود به مقصد نامعتبر رفت.")
            total = int(resp.headers.get("Content-Length") or expected_size or 0)
            with open(part, "wb") as fh:
                while True:
                    chunk = resp.read(1024 * 256)
                    if not chunk:
                        break
                    fh.write(chunk)
                    digest.update(chunk)
                    done += len(chunk)
                    if progress_cb:
                        progress_cb(done, total)
        if expected_size and done != int(expected_size):
            raise AppUpdateError(
                "دانلود ناقص بود؛ دوباره امتحان کنید."
            )
        actual_sha = digest.hexdigest()
        if expected_sha and actual_sha != expected_sha:
            raise AppUpdateError(
                "فایل دانلودشده سالم نیست (چک‌سام نمی‌خواند)؛ دوباره امتحان کنید."
            )
        info = stage_zip_file(part, v, url=url, sha256=actual_sha)
    except AppUpdateError:
        part.unlink(missing_ok=True)
        raise
    except Exception as exc:
        part.unlink(missing_ok=True)
        raise AppUpdateError(f"دانلود به‌روزرسانی ناموفق بود: {exc}") from exc
    part.unlink(missing_ok=True)
    return info


def _ps_quote(path: Path | str) -> str:
    return "'" + str(path).replace("'", "''") + "'"


def write_updater_script(
    *,
    payload_dir: Path,
    staging_dir: Path,
    install_dir: Path,
    app_pid: int,
    backend_pid: int,
) -> Path:
    """PowerShell updater: wait for exit, swap folders (previous
    install kept as ``<install>.backup``), relaunch, clean staging."""
    root = update_root()
    root.mkdir(parents=True, exist_ok=True)
    script = root / "apply-update.ps1"
    log = root / "apply-update.log"
    script.write_text(
        "$ErrorActionPreference = 'Stop'\n"
        f"$payload = {_ps_quote(payload_dir)}\n"
        f"$staging = {_ps_quote(staging_dir)}\n"
        f"$install = {_ps_quote(install_dir)}\n"
        f"$log = {_ps_quote(log)}\n"
        "function Log($m) { Add-Content -LiteralPath $log -Value "
        "((Get-Date -Format s) + ' ' + $m) }\n"
        "try {\n"
        # Wait for the Flutter app and this backend to fully exit so
        # no exe/dll is locked during the swap.
        f"  foreach ($pidToWait in @({int(app_pid)}, {int(backend_pid)})) {{\n"
        "    if ($pidToWait -gt 0) {\n"
        "      try { Wait-Process -Id $pidToWait -Timeout 120 "
        "-ErrorAction SilentlyContinue } catch {}\n"
        "    }\n"
        "  }\n"
        "  Start-Sleep -Seconds 1\n"
        "  $parent = Split-Path -Parent $install\n"
        "  $leaf = Split-Path -Leaf $install\n"
        "  $incoming = Join-Path $parent ($leaf + '.incoming')\n"
        "  $backup = Join-Path $parent ($leaf + '.backup')\n"
        "  if (Test-Path -LiteralPath $incoming) {\n"
        "    Remove-Item -LiteralPath $incoming -Recurse -Force\n"
        "  }\n"
        "  Copy-Item -LiteralPath $payload -Destination $incoming -Recurse\n"
        f"  if (-not (Test-Path -LiteralPath (Join-Path $incoming {_ps_quote(APP_EXE)}))) {{\n"
        "    throw 'staged app exe missing'\n"
        "  }\n"
        "  if (Test-Path -LiteralPath $backup) {\n"
        "    Remove-Item -LiteralPath $backup -Recurse -Force\n"
        "  }\n"
        "  Rename-Item -LiteralPath $install -NewName ($leaf + '.backup')\n"
        "  try {\n"
        "    Rename-Item -LiteralPath $incoming -NewName $leaf\n"
        "  } catch {\n"
        "    Rename-Item -LiteralPath $backup -NewName $leaf\n"
        "    throw\n"
        "  }\n"
        f"  Start-Process -FilePath (Join-Path $install {_ps_quote(APP_EXE)}) "
        "-WorkingDirectory $install\n"
        "  Remove-Item -LiteralPath $staging -Recurse -Force "
        "-ErrorAction SilentlyContinue\n"
        "  Log 'update applied'\n"
        "} catch {\n"
        "  Log ('update failed: ' + $_.Exception.Message)\n"
        f"  $exe = Join-Path $install {_ps_quote(APP_EXE)}\n"
        "  if (Test-Path -LiteralPath $exe) {\n"
        "    Start-Process -FilePath $exe -WorkingDirectory $install\n"
        "  }\n"
        "}\n"
        "Remove-Item -LiteralPath $PSCommandPath -Force "
        "-ErrorAction SilentlyContinue\n",
        encoding="utf-8",
    )
    return script


def install_dir() -> Path | None:
    """Folder of the running (frozen) backend = the app install folder."""
    override = os.environ.get("OCR_BY_MORI_INSTALL_DIR")
    if override:
        return Path(override)
    if getattr(sys, "frozen", False):
        return Path(sys.executable).resolve().parent
    return None


def launch_staged_install(app_pid: int) -> dict:
    """Start the updater script; the UI must exit right after this."""
    status = staged_status()
    if not status.get("staged"):
        raise AppUpdateError("به‌روزرسانی آماده‌ای برای نصب وجود ندارد.")
    if sys.platform != "win32":
        raise AppUpdateError("نصب خودکار به‌روزرسانی فقط روی ویندوز انجام می‌شود.")
    target = install_dir()
    if target is None:
        raise AppUpdateError(
            "در حالت توسعه نصب خودکار انجام نمی‌شود؛ نسخهٔ منتشرشده را اجرا کنید."
        )
    script = write_updater_script(
        payload_dir=Path(status["payload_dir"]),
        staging_dir=Path(status["staging_dir"]),
        install_dir=target,
        app_pid=int(app_pid or 0),
        backend_pid=os.getpid(),
    )
    flags = getattr(subprocess, "CREATE_NO_WINDOW", 0) | getattr(
        subprocess, "DETACHED_PROCESS", 0
    )
    subprocess.Popen(  # noqa: S603
        [
            "powershell",
            "-NoProfile",
            "-ExecutionPolicy",
            "Bypass",
            "-WindowStyle",
            "Hidden",
            "-File",
            str(script),
        ],
        creationflags=flags,
        close_fds=True,
    )
    return {**status, "installing": True}
