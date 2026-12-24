"""Staged in-app self-update for the Windows app.

Flow (Telegram-style, like the engine update):
  1. ``download_and_stage`` downloads the GitHub release zip into
     ``%APPDATA%\\OCR by Mori\\update\\<version>\\``, verifies its size /
     sha256 when the release metadata provides them, and safely
     extracts it there. Nothing in the install folder is touched.
  2. The UI then offers «راه‌اندازی مجدد» / «بعداً». On restart,
     ``launch_staged_install`` runs the updater shipped inside the
     staged payload (``updater/apply-update.bat``; generated script
     only as fallback for old payloads) that waits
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

from . import APP_VERSION, REPO, applog
from .paths import app_data_dir
from .updater import is_newer

APP_EXE = "OCR by Mori.exe"
BACKEND_EXE = "ocr-backend.exe"
# Standalone updater shipped inside the release payload, so the NEW
# version's updater performs the swap. Generating the script from the
# running (old) version meant updater fixes only took effect one
# version later (Mori, 2026-12-15: root-fix it).
PAYLOAD_UPDATER_REL = Path("engine") / "updater" / "apply-update.bat"
# Pre-0.9.7 payloads shipped updater/ at the payload root.
LEGACY_PAYLOAD_UPDATER_REL = Path("updater") / "apply-update.bat"
BACKEND_REL = Path("engine") / BACKEND_EXE
# Strip Mark-of-the-Web (Zone.Identifier ADS) from the swapped-in
# install so Windows SmartScreen does not prompt on first launch
# after an in-app update (Mori had to tick Unblock by hand,
# 2026-12-16). $env:INSTALL avoids quoting a path with spaces.
UNBLOCK_LINE = (
    'powershell -NoProfile -ExecutionPolicy Bypass -Command '
    '"Get-ChildItem -LiteralPath $env:INSTALL -Recurse -File '
    '-ErrorAction SilentlyContinue | '
    'Unblock-File -ErrorAction SilentlyContinue" >nul 2>&1'
)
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


def _payload_valid(payload: Path) -> bool:
    """True when [payload] holds a runnable app.

    Legacy flat package: OCR by Mori.exe + engine/ocr-backend.exe at the
    root. Option 2 package (v1.0.1+): root launcher OCR by Mori.exe plus
    app_files/OCR by Mori.exe and app_files/engine/ocr-backend.exe.
    """
    if not (payload / APP_EXE).is_file():
        return False
    if (payload / BACKEND_REL).is_file() or (payload / BACKEND_EXE).is_file():
        return True
    nested = payload / "app_files"
    return (nested / APP_EXE).is_file() and (
        (nested / BACKEND_REL).is_file() or (nested / BACKEND_EXE).is_file()
    )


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
    if not _payload_valid(payload):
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


def _strip_motw(root: Path) -> None:
    """Remove Zone.Identifier ADS under root (Windows only, best
    effort). Python extraction does not propagate the zip's
    Mark-of-the-Web, but strip anyway in case staging ever comes
    from an Explorer-extracted/manual zip."""
    if sys.platform != "win32":
        return
    for path in root.rglob("*"):
        if path.is_file():
            try:
                os.remove(f"{path}:Zone.Identifier")
            except OSError:
                pass


def _find_payload(extracted: Path) -> Path:
    """Folder holding both exes (release zip wraps them in
    «OCR by Mori/», but tolerate a flat zip too). For the Option 2
    package the payload is the whole root (launcher + app_files/), not
    the inner app_files folder."""
    candidates = [extracted, extracted / "OCR by Mori"]
    candidates += [p for p in extracted.iterdir() if p.is_dir()]
    for cand in candidates:
        if (cand / APP_EXE).is_file() and (cand / "app_files" / APP_EXE).is_file():
            return cand
    for cand in candidates:
        if (cand / APP_EXE).is_file() and (
            (cand / BACKEND_REL).is_file() or (cand / BACKEND_EXE).is_file()
        ):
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
        _strip_motw(extracted)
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
        applog.error("update", f"stage validation failed version={v}")
        raise AppUpdateError("آماده‌سازی به‌روزرسانی ناموفق بود.")
    applog.info("update", f"staged version={v} payload={info['payload_dir']}")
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
    except AppUpdateError as exc:
        applog.error("update", f"download/stage failed version={v}: {exc}")
        part.unlink(missing_ok=True)
        raise
    except Exception as exc:
        applog.exception("update", f"download failed version={v}", exc)
        part.unlink(missing_ok=True)
        raise AppUpdateError(f"دانلود به‌روزرسانی ناموفق بود: {exc}") from exc
    part.unlink(missing_ok=True)
    return info


def _bat_escape(value: Path | str) -> str:
    """Escape a literal path for a .bat file: % must be doubled or
    cmd would expand it as a variable. (Double quotes cannot appear
    in Windows paths, so quoted set "..." is safe.)"""
    return str(value).replace("%", "%%")


def _append_log(log: Path, message: str) -> None:
    try:
        log.parent.mkdir(parents=True, exist_ok=True)
        with open(log, "a", encoding="utf-8") as fh:
            fh.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S')} {message}\n")
    except OSError:
        pass


def write_updater_script(
    *,
    payload_dir: Path,
    staging_dir: Path,
    install_dir: Path,
    app_pid: int,
    backend_pid: int,
    run_id: str = "",
) -> Path:
    """cmd (.bat) updater: wait for exit, swap folders (previous
    install kept as ``<install>.backup``), relaunch, clean staging.

    v0.9 used a hidden PowerShell script that never ran on Mori's PC
    (no log, .ps1 left behind, old version relaunched -> update
    loop). A .bat has no execution-policy gate, runs in a visible
    console, and logs from its very first line; the backend also
    writes the log before launching and verifies the "updater
    started" marker before telling the UI it may exit.
    """
    root = update_root()
    root.mkdir(parents=True, exist_ok=True)
    script = root / "apply-update.bat"
    log = root / "apply-update.log"
    # Stale v0.9 PowerShell updater must never run later by accident.
    (root / "apply-update.ps1").unlink(missing_ok=True)
    payload = _bat_escape(payload_dir)
    staging = _bat_escape(staging_dir)
    install = _bat_escape(install_dir)
    log_esc = _bat_escape(log)
    lines = [
        "@echo off",
        "chcp 65001 >nul",
        # Never run with cwd inside the install folder: that alone
        # can lock the folder against the rename swap.
        "cd /d %TEMP%",
        # First real action: prove we started (backend waits for
        # this marker before letting the UI exit).
        f'echo %DATE% %TIME% updater started {run_id} >> "{log_esc}"',
        "setlocal DisableDelayedExpansion",
        "title OCR by Mori - update",
        f'set "PAYLOAD={payload}"',
        f'set "STAGING={staging}"',
        f'set "INSTALL={install}"',
        f'set "LOG={log_esc}"',
        'for %%I in ("%INSTALL%") do set "PARENT=%%~dpI"',
        'for %%I in ("%INSTALL%") do set "LEAF=%%~nxI"',
        'set "INCOMING=%PARENT%%LEAF%.incoming"',
        'set "BACKUP=%PARENT%%LEAF%.backup"',
        "echo Updating OCR by Mori, please wait...",
        f'echo %DATE% %TIME% waiting for app exit >> "%LOG%"',
    ]
    for pid in (int(app_pid), int(backend_pid)):
        if pid > 0:
            lines += [
                "set /a TRIES=0",
                f":wait_{pid}",
                f'tasklist /FI "PID eq {pid}" /NH 2>nul | find "{pid}" >nul',
                "if errorlevel 1 goto waited_" + str(pid),
                "set /a TRIES+=1",
                "if %TRIES% GEQ 120 goto waited_" + str(pid),
                "timeout /t 1 /nobreak >nul",
                f"goto wait_{pid}",
                f":waited_{pid}",
            ]
    lines += [
        "timeout /t 1 /nobreak >nul",
        # v0.9.2: app/backend PIDs exited but a child/remnant process
        # still locked the install folder, so the rename swap failed
        # (manual rename worked once Mori closed everything). Force-
        # kill any remaining app/backend processes, then wait until
        # none remain before copying/swapping.
        f'echo %DATE% %TIME% closing remaining app processes >> "%LOG%"',
        f'taskkill /IM "{APP_EXE}" /F >nul 2>&1',
        f'taskkill /IM "{BACKEND_EXE}" /F >nul 2>&1',
        "set /a TRIES=0",
        ":wait_none",
        f'tasklist /FI "IMAGENAME eq {APP_EXE}" /NH 2>nul | find /I "{APP_EXE}" >nul',
        "if not errorlevel 1 goto still_running",
        f'tasklist /FI "IMAGENAME eq {BACKEND_EXE}" /NH 2>nul | find /I "{BACKEND_EXE}" >nul',
        "if errorlevel 1 goto none_running",
        ":still_running",
        "set /a TRIES+=1",
        "if %TRIES% GEQ 30 goto swap_failed",
        f'taskkill /IM "{APP_EXE}" /F >nul 2>&1',
        f'taskkill /IM "{BACKEND_EXE}" /F >nul 2>&1',
        "timeout /t 1 /nobreak >nul",
        "goto wait_none",
        ":none_running",
        "timeout /t 1 /nobreak >nul",
        'echo %DATE% %TIME% copying new version >> "%LOG%"',
        'if exist "%INCOMING%" rmdir /s /q "%INCOMING%"',
        'robocopy "%PAYLOAD%" "%INCOMING%" /E /NFL /NDL /NJH /NJS /NP >nul',
        "if errorlevel 8 goto copy_failed",
        f'if not exist "%INCOMING%\\{APP_EXE}" goto copy_failed',
        'if exist "%BACKUP%" rmdir /s /q "%BACKUP%"',
        "set /a TRIES=0",
        ":swap_old",
        'move "%INSTALL%" "%BACKUP%" >nul 2>&1',
        "if not errorlevel 1 goto swapped_old",
        "set /a TRIES+=1",
        "if %TRIES% GEQ 30 goto swap_failed",
        "timeout /t 1 /nobreak >nul",
        "goto swap_old",
        ":swapped_old",
        'move "%INCOMING%" "%INSTALL%" >nul 2>&1',
        "if not errorlevel 1 goto swapped_new",
        'move "%BACKUP%" "%INSTALL%" >nul 2>&1',
        "goto swap_failed",
        ":swapped_new",
        'echo %DATE% %TIME% update applied >> "%LOG%"',
        # Unblock (strip Zone.Identifier) before relaunch so
        # SmartScreen does not prompt on the new install.
        UNBLOCK_LINE,
        f'start "" /D "%INSTALL%" "%INSTALL%\\{APP_EXE}"',
        'rmdir /s /q "%STAGING%" >nul 2>&1',
        "goto cleanup",
        ":copy_failed",
        'echo %DATE% %TIME% update failed: copy >> "%LOG%"',
        "echo Update failed while copying files. The old version will reopen.",
        "goto relaunch_old",
        ":swap_failed",
        'echo %DATE% %TIME% update failed: swap >> "%LOG%"',
        # Diagnosis: which process still holds the folder?
        f'tasklist /FI "IMAGENAME eq {APP_EXE}" >> "%LOG%" 2>&1',
        f'tasklist /FI "IMAGENAME eq {BACKEND_EXE}" >> "%LOG%" 2>&1',
        "echo Update failed while replacing files. The old version will reopen.",
        ":relaunch_old",
        f'if exist "%INSTALL%\\{APP_EXE}" start "" /D "%INSTALL%" "%INSTALL%\\{APP_EXE}"',
        "pause",
        ":cleanup",
        '(goto) 2>nul & del "%~f0"',
    ]
    script.write_bytes(("\r\n".join(lines) + "\r\n").encode("utf-8"))
    return script


def _normalize_bat_crlf(data: bytes) -> bytes:
    """Force CRLF line endings for a .bat script.

    cmd.exe goto/call labels fail in LF-only batch files (v0.9.4's
    shipped updater exited instantly: 'launch not verified exit=1').
    Normalize whatever the payload carries so even an LF payload runs.
    """
    text = data.replace(b"\r\n", b"\n").replace(b"\r", b"\n")
    if not text.endswith(b"\n"):
        text += b"\n"
    return text.replace(b"\n", b"\r\n")


def prepare_updater(
    *,
    payload_dir: Path,
    staging_dir: Path,
    install_dir: Path,
    app_pid: int,
    backend_pid: int,
    run_id: str = "",
) -> tuple[Path, list[str], str]:
    """Pick the updater to run: the staged payload's own script first.

    Returns (script_path, extra_args, source) where source is
    "payload" or "generated". The payload script is copied out of the
    staging folder first (it deletes staging at the end and itself),
    and receives install/staging/payload/log/PIDs/run-id as arguments.
    Falls back to the generated script only when the payload has no
    usable updater (releases before v0.9.3).
    """
    root = update_root()
    root.mkdir(parents=True, exist_ok=True)
    (root / "apply-update.ps1").unlink(missing_ok=True)
    log = root / "apply-update.log"
    # Option 2 payloads (v1.0.1+): the launcher sits at the payload root
    # and everything else, including the shipped updater, lives inside
    # app_files/ (app_files/engine/updater/apply-update.bat). Look there
    # too, otherwise option 2 always fell back to the generated script.
    payload = Path(payload_dir)
    candidates = [
        payload / PAYLOAD_UPDATER_REL,
        payload / "app_files" / PAYLOAD_UPDATER_REL,
        payload / LEGACY_PAYLOAD_UPDATER_REL,
        payload / "app_files" / LEGACY_PAYLOAD_UPDATER_REL,
    ]
    candidate = next((c for c in candidates if c.is_file()), None)
    try:
        data = candidate.read_bytes() if candidate is not None else b""
    except OSError:
        data = b""
    # Sanity: a real updater, not a truncated/foreign file.
    if 200 < len(data) < 200_000 and b"updater started" in data:
        script = root / "apply-update.bat"
        script.write_bytes(_normalize_bat_crlf(data))
        args = [
            str(payload_dir),
            str(staging_dir),
            str(install_dir),
            str(log),
            str(int(app_pid or 0)),
            str(int(backend_pid or 0)),
            str(run_id),
        ]
        return script, args, "payload"
    script = write_updater_script(
        payload_dir=payload_dir,
        staging_dir=staging_dir,
        install_dir=install_dir,
        app_pid=app_pid,
        backend_pid=backend_pid,
        run_id=run_id,
    )
    return script, [], "generated"



def install_dir() -> Path | None:
    """Install root of the running (frozen) app.

    Legacy flat package: <root>/OCR by Mori.exe + <root>/engine/….
    Option 2 package (v1.0.1+): <root>/OCR by Mori.exe (launcher) +
    <root>/app_files/OCR by Mori.exe + <root>/app_files/engine/… The
    backend exe lives in engine/ in both layouts.
    """
    override = os.environ.get("OCR_BY_MORI_INSTALL_DIR")
    if override:
        return Path(override)
    if getattr(sys, "frozen", False):
        exe_dir = Path(sys.executable).resolve().parent  # <app>/engine
        app_dir = exe_dir.parent
        if (
            app_dir.name.lower() == "app_files"
            and (app_dir.parent / APP_EXE).is_file()
        ):
            return app_dir.parent
        if (app_dir / APP_EXE).is_file() and (app_dir / "data").is_dir():
            return app_dir
        return exe_dir
    return None


def updater_stderr_log(log: Path) -> Path:
    """Separate stderr file for the cmd.exe launch line (v1.0.3).

    cmd.exe keeps the file named in its own `2>>` redirection open for
    the whole lifetime of the batch process. Redirecting stderr into
    apply-update.log therefore locked that file exclusively, so the
    updater's own first `echo ... updater started <run> >> "%LOG%"`
    failed with "The process cannot access the file because it is being
    used by another process.", the marker never appeared and the launch
    timed out after 15 s (Mori's v1.0.2 log). stderr goes to its own
    apply-update-stderr.log so apply-update.log stays writable by the
    .bat (and by this module).
    """
    text = str(log)
    cut = max(text.rfind("/"), text.rfind("\\"))
    if cut >= 0:
        return Path(text[: cut + 1] + "apply-update-stderr.log")
    return Path("apply-update-stderr.log")


def updater_command(
    script: Path, args: list[str], log: Path, stderr_log: Path | None = None
) -> str:
    """Single cmd.exe command line for launching the updater .bat.

    Popen(["cmd", "/c", script, *args]) breaks when the script path
    AND argument paths contain spaces (Mori: "OCR by Mori" in both):
    Python quotes each, and cmd /c strips the outer pair of quotes
    when the command line holds multiple quoted strings, mangling
    the invocation so the .bat never starts (exit=1, no marker,
    v0.9.3->v0.9.5). The fix is one string with doubled outer
    quotes: cmd /c ""<script>" "<arg>" ..." — cmd strips only the
    outer pair, leaving the inner quoting intact. stderr is appended
    to a SEPARATE log file (apply-update-stderr.log, never `log`
    itself) so cmd.exe does not hold apply-update.log locked while
    the .bat writes its `updater started` marker into it (v1.0.2
    bug); stdout stays on the visible console.
    """
    if stderr_log is None:
        stderr_log = updater_stderr_log(log)
    inner = subprocess.list2cmdline([str(script), *args])
    inner += f" 2>>{subprocess.list2cmdline([str(stderr_log)])}"
    return f'cmd /c "{inner}"'


def launch_staged_install(app_pid: int) -> dict:
    """Start the updater and verify it actually started.

    The UI exits only when this returns normally; any launch failure
    raises AppUpdateError, which Settings shows while the app stays
    open (v0.9 exited blindly and looped on the old version).
    """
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
    run_id = f"{int(time.time())}-{os.getpid()}"
    log = update_root() / "apply-update.log"
    stderr_log = updater_stderr_log(log)
    # Log exists from this moment, even if launching fails outright.
    _append_log(
        log,
        f"launch requested run={run_id} version={status.get('version')} "
        f"install={target}",
    )
    script, script_args, script_source = prepare_updater(
        payload_dir=Path(status["payload_dir"]),
        staging_dir=Path(status["staging_dir"]),
        install_dir=target,
        app_pid=int(app_pid or 0),
        backend_pid=os.getpid(),
        run_id=run_id,
    )
    _append_log(log, f"updater source={script_source} run={run_id}")
    applog.info(
        "update",
        f"install launch version={status.get('version')} "
        f"source={script_source} run={run_id}",
    )
    # Visible console (no CREATE_NO_WINDOW / DETACHED_PROCESS): the
    # user sees progress and any error instead of a silent loop.
    flags = getattr(subprocess, "CREATE_NEW_CONSOLE", 0) | getattr(
        subprocess, "CREATE_NEW_PROCESS_GROUP", 0
    )
    try:
        proc = subprocess.Popen(  # noqa: S603
            updater_command(script, script_args, log, stderr_log),
            creationflags=flags,
            close_fds=True,
        )
    except OSError as exc:
        applog.exception("update", f"updater launch failed run={run_id}", exc)
        _append_log(log, f"launch failed run={run_id}: {exc}")
        raise AppUpdateError(
            "برنامهٔ به‌روزرسانی اجرا نشد؛ برنامه باز می‌ماند. "
            f"جزئیات در فایل لاگ است: {log}"
        ) from exc
    marker = f"updater started {run_id}"
    deadline = time.time() + 15
    while time.time() < deadline:
        try:
            if marker in log.read_text(encoding="utf-8", errors="replace"):
                _append_log(log, f"launch verified run={run_id}")
                return {**status, "installing": True}
        except OSError:
            pass
        if proc.poll() is not None:
            break
        time.sleep(0.25)
    # Updater never proved it started: kill it so it cannot swap
    # files under the still-running app, and surface the failure.
    try:
        proc.terminate()
    except OSError:
        pass
    applog.error(
        "update",
        f"updater launch not verified run={run_id} exit={proc.poll()}",
    )
    _append_log(
        log, f"launch not verified run={run_id} exit={proc.poll()}"
    )
    raise AppUpdateError(
        "برنامهٔ به‌روزرسانی شروع نشد؛ برنامه باز می‌ماند و دوباره "
        f"تلاش کنید. جزئیات در فایل لاگ است: {log}"
    )
