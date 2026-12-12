"""Online self-update.

Checks two sources (both read-only, no account needed):
  a. PyPI — latest ketab-ocr engine version.
  b. GitHub releases of m0riii/ocr-by-mori — latest app release.

Because the engine is bundled inside the frozen app, a newer engine only
reaches the user through a new app release: if a newer app release exists,
offer to download the asset for the current platform and install it. If a
newer engine exists but no app release bundles it yet, say so plainly and
link to the repo.

BUG #9 (v0.5 root cause): this repo is PRIVATE, so the GitHub API answers
unauthenticated requests with HTTP 404 — and the old code swallowed that
as "no newer release", so the app always reported "up to date" and never
offered an update, whatever the user pressed. The check now reports the
failure honestly (app_check_error) instead of lying, and it accepts a
read-only GitHub token (entered once by the user in Settings, stored only
in the local settings file, never shipped) so the private repo's releases
can be read. Making the repo public would also fix it with no token.
"""

from __future__ import annotations

import json
import os
import platform
import re
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
from pathlib import Path

from . import APP_VERSION, ENGINE_VERSION, REPO, SUPPORT_EMAIL  # noqa: F401  (re-exported)

PYPI_URL = "https://pypi.org/pypi/ketab-ocr/json"
GITHUB_LATEST_URL = f"https://api.github.com/repos/{REPO}/releases/latest"
REPO_URL = f"https://github.com/{REPO}"

TIMEOUT = 10


def _parse_version(s: str) -> tuple[int, ...]:
    parts = []
    for piece in re.split(r"[.\-+_]", str(s).strip().lstrip("v")):
        m = re.match(r"(\d+)", piece)
        parts.append(int(m.group(1)) if m else 0)
    return tuple(parts) or (0,)


def is_newer(latest: str, current: str) -> bool:
    return _parse_version(latest) > _parse_version(current)


def _get_json(url: str, token: str | None = None) -> tuple[int | None, dict | None]:
    """GET a JSON URL. Returns (http_status, data).

    status is None when the request never reached the server (offline/DNS);
    data is None on any HTTP error (404/403/...) — the caller must not
    treat that as "nothing new".
    """
    headers = {"User-Agent": "OCR-by-Mori"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    try:
        req = urllib.request.Request(url, headers=headers)
        with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        return exc.code, None
    except Exception:
        return None, None


def bundled_engine_version() -> str:
    """Engine version inside this build (package metadata, else the constant)."""
    try:
        from importlib.metadata import version

        return version("ketab-ocr")
    except Exception:
        return ENGINE_VERSION


def check_updates(github_token: str | None = None) -> dict:
    """Query both sources. Returns a dict; 'offline' is True when neither
    source could be reached (caller should stay silent then).

    'app_check_error' is None on a successful app check, else one of:
      'private_or_not_found' — GitHub answered 404: the repo is private
        (or renamed) and the request had no usable token.
      'rate_limited' — GitHub answered 403 (rate limit / bad token).
      'unreachable' — the GitHub request failed at the network level.
    A failed app check NEVER means "up to date" — the caller must say so
    instead of reporting the app as current.
    """
    result: dict = {
        "offline": False,
        "engine_latest": None,
        "engine_newer": False,
        "app_latest": None,
        "app_newer": False,
        "app_assets": [],
        "app_release_url": None,
        "app_check_error": None,
    }
    pypi_status, pypi = _get_json(PYPI_URL)
    gh_status, gh = _get_json(GITHUB_LATEST_URL, token=github_token)
    if pypi is None and gh is None:
        result["offline"] = True
        return result
    if pypi:
        latest = (pypi.get("info") or {}).get("version")
        if latest:
            result["engine_latest"] = latest
            result["engine_newer"] = is_newer(latest, bundled_engine_version())
    if gh:
        tag = gh.get("tag_name") or ""
        latest = tag.lstrip("v")
        if latest:
            result["app_latest"] = latest
            result["app_newer"] = is_newer(latest, APP_VERSION)
            result["app_assets"] = gh.get("assets") or []
            result["app_release_url"] = gh.get("html_url") or REPO_URL
    elif gh_status == 404:
        result["app_check_error"] = "private_or_not_found"
    elif gh_status == 403:
        result["app_check_error"] = "rate_limited"
    elif gh_status is None:
        result["app_check_error"] = "unreachable"
    else:
        result["app_check_error"] = f"http_{gh_status}"
    return result


def asset_for_current_platform(assets: list[dict]) -> dict | None:
    """Pick the download asset matching this OS, or None."""
    system = platform.system()
    for asset in assets:
        name = (asset.get("name") or "").lower()
        url = asset.get("browser_download_url")
        if not url:
            continue
        if system == "Windows" and "windows" in name and name.endswith(".zip"):
            return asset
        if system == "Darwin" and "macos" in name and (name.endswith(".dmg") or name.endswith(".zip")):
            return asset
        if system == "Linux" and "linux" in name and name.endswith(".zip"):
            return asset
    return None


def download_file(url: str, dest: Path, progress_cb=None) -> Path:
    """Download with optional progress callback (done_bytes, total_bytes)."""
    req = urllib.request.Request(url, headers={"User-Agent": "OCR-by-Mori"})
    with urllib.request.urlopen(req, timeout=60) as resp:
        total = int(resp.headers.get("Content-Length") or 0)
        done = 0
        with open(dest, "wb") as fh:
            while True:
                chunk = resp.read(1024 * 256)
                if not chunk:
                    break
                fh.write(chunk)
                done += len(chunk)
                if progress_cb:
                    progress_cb(done, total)
    return dest


def _current_app_dir() -> Path | None:
    """Folder containing the running app (frozen) — the folder the update
    replaces. None when running from source."""
    if getattr(sys, "frozen", False):
        return Path(sys.executable).resolve().parent
    return None


def install_update_windows(zip_path: Path) -> str:
    """Replace the running Windows app with the downloaded zip.

    Writes a small updater .bat that waits for this process to exit, expands
    the zip over the app folder, relaunches the new exe and deletes itself.
    Returns a short human message; raises on failure.

    NOTE: the release zip contains the top-level folder "OCR by Mori"
    (Compress-Archive of dist/"OCR by Mori"), so the zip must be expanded
    into the PARENT of the app folder — expanding into the app folder
    itself would nest a second "OCR by Mori" inside it and leave the old
    exe in place.
    """
    app_dir = _current_app_dir()
    if app_dir is None:
        # Dev run: just open the downloaded file.
        os.startfile(str(zip_path))  # noqa: S606
        return "فایل به‌روزرسانی دانلود شد و باز شد."
    exe = app_dir / "OCR by Mori.exe"
    bat = Path(tempfile.gettempdir()) / "ocr-by-mori-update.bat"
    bat.write_text(
        "@echo off\r\n"
        "timeout /t 3 /nobreak >nul\r\n"
        f'powershell -NoProfile -Command "Expand-Archive -Force \'{zip_path}\' \'{app_dir.parent}\'"\r\n'
        f'start "" "{exe}"\r\n'
        'del "%~f0"\r\n',
        encoding="utf-8",
    )
    os.startfile(str(bat))  # noqa: S606
    return "به‌روزرسانی در حال نصب است — برنامه بسته و با نسخهٔ جدید باز می‌شود."


def install_update_macos(asset_path: Path) -> str:
    """Install the downloaded macOS update (.dmg or .zip).

    .dmg: open it and let the user drag the app to Applications.
    .zip: extract, then a helper script replaces the running .app after this
    process exits and relaunches it. Falls back to opening the file.
    """
    if asset_path.suffix.lower() == ".dmg":
        subprocess.Popen(["open", str(asset_path)])
        return "فایل .dmg باز شد — برنامهٔ جدید را به پوشهٔ Applications بکشید."
    # .zip with a .app inside
    tmp = Path(tempfile.mkdtemp(prefix="ocr-by-mori-update-"))
    import zipfile

    with zipfile.ZipFile(asset_path) as zf:
        zf.extractall(tmp)
    apps = list(tmp.glob("*.app"))
    if not apps:
        subprocess.Popen(["open", str(asset_path)])
        return "فایل به‌روزرسانی دانلود شد و باز شد."
    new_app = apps[0]
    exe = Path(sys.executable).resolve()
    # .../OCR by Mori.app/Contents/MacOS/OCR by Mori  ->  .../OCR by Mori.app
    current_app = None
    for parent in exe.parents:
        if parent.suffix == ".app":
            current_app = parent
            break
    if current_app is None:
        subprocess.Popen(["open", str(new_app)])
        return "نسخهٔ جدید باز شد — آن را جایگزین نسخهٔ قدیمی کنید."
    script = tmp / "update.sh"
    script.write_text(
        "#!/bin/bash\n"
        "sleep 3\n"
        f'rm -rf "{current_app}"\n'
        f'cp -R "{new_app}" "{current_app}"\n'
        f'open "{current_app}"\n'
        f'rm -rf "{tmp}"\n',
        encoding="utf-8",
    )
    script.chmod(0o755)
    subprocess.Popen(["/bin/bash", str(script)])
    return "به‌روزرسانی در حال نصب است — برنامه بسته و با نسخهٔ جدید باز می‌شود."


def install_update(asset_path: Path) -> str:
    system = platform.system()
    if system == "Windows":
        return install_update_windows(asset_path)
    if system == "Darwin":
        return install_update_macos(asset_path)
    subprocess.Popen(["xdg-open", str(asset_path)])
    return "فایل به‌روزرسانی دانلود شد و باز شد."
