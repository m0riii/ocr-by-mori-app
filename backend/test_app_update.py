"""Local tests for staged app self-update. No network: a fake opener
serves an in-memory release zip. Run: python3 backend/test_app_update.py"""

from __future__ import annotations

import hashlib
import io
import os
import sys
import tempfile
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
os.environ["OCR_BY_MORI_DATA_DIR"] = tempfile.mkdtemp(prefix="ocr-app-update-")

from ocr_by_mori import app_update  # noqa: E402

VERSION = "9.9.9"
URL = (
    "https://github.com/m0riii/ocr-by-mori-app/releases/download/"
    f"v{VERSION}/OCR-by-Mori-windows.zip"
)


def make_zip(members: dict[str, bytes]) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as zf:
        for name, data in members.items():
            zf.writestr(name, data)
    return buf.getvalue()


class FakeResponse(io.BytesIO):
    def __init__(self, data: bytes):
        super().__init__(data)
        self.headers = {"Content-Length": str(len(data))}

    def geturl(self) -> str:
        return "https://release-assets.githubusercontent.com/fake"

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()


def main() -> None:
    good = make_zip(
        {
            "OCR by Mori/OCR by Mori.exe": b"new-app",
            "OCR by Mori/ocr-backend.exe": b"new-backend",
            "OCR by Mori/data/app.so": b"x",
        }
    )
    sha = hashlib.sha256(good).hexdigest()
    progress = []
    info = app_update.download_and_stage(
        URL,
        VERSION,
        expected_size=len(good),
        sha256=f"sha256:{sha}",
        progress_cb=lambda d, t: progress.append((d, t)),
        opener=lambda req, timeout=0: FakeResponse(good),
    )
    assert info["staged"] and info["version"] == VERSION, info
    assert progress and progress[-1] == (len(good), len(good)), progress
    assert Path(info["payload_dir"], "OCR by Mori.exe").read_bytes() == b"new-app"
    status = app_update.staged_status(current_version="0.8.1")
    assert status["staged"] and status["version"] == VERSION, status
    print("download+stage ok:", status["staging_dir"])

    # URL guard: other repos / http / wrong version are rejected.
    for bad_url, bad_version in [
        ("https://github.com/evil/repo/releases/download/v9.9.9/x.zip", VERSION),
        (URL.replace("https://", "http://"), VERSION),
        (URL, "9.9.8"),
        (URL.replace(".zip", ".exe"), VERSION),
    ]:
        try:
            app_update.validate_release_url(bad_url, bad_version)
        except app_update.AppUpdateError:
            pass
        else:
            raise AssertionError(f"accepted bad url {bad_url} {bad_version}")
    print("url guard ok")

    # Checksum mismatch: error and no partial staging for that version.
    try:
        app_update.download_and_stage(
            URL.replace(VERSION, "9.9.10"),
            "9.9.10",
            expected_size=len(good),
            sha256="0" * 64,
            opener=lambda req, timeout=0: FakeResponse(good),
        )
    except app_update.AppUpdateError:
        pass
    else:
        raise AssertionError("sha mismatch accepted")
    assert not (app_update.update_root() / "9.9.10").exists()
    assert not list(app_update.update_root().glob("*.part"))
    print("sha mismatch cleanup ok")

    # Zip-slip member is rejected and leaves no staging folder.
    evil = make_zip(
        {
            "OCR by Mori/OCR by Mori.exe": b"x",
            "OCR by Mori/ocr-backend.exe": b"x",
            "../evil.txt": b"evil",
        }
    )
    try:
        app_update.stage_zip_file(
            _write_tmp(evil), "9.9.11"
        )
    except app_update.AppUpdateError:
        pass
    else:
        raise AssertionError("zip-slip accepted")
    assert not (app_update.update_root() / "9.9.11").exists()
    print("zip-slip guard ok")

    # Updater script: waits for both pids, backs up, swaps, relaunches,
    # cleans staging. (Generated only — never executed here.)
    script = app_update.write_updater_script(
        payload_dir=Path(info["payload_dir"]),
        staging_dir=Path(info["staging_dir"]),
        install_dir=Path("C:/Users/Mori/OCR by Mori"),
        app_pid=111,
        backend_pid=222,
    )
    text = script.read_text(encoding="utf-8")
    assert script.name == "apply-update.bat", script
    assert b"\r\n" in script.read_bytes()
    for needle in [
        "updater started",
        "tasklist",
        "111",
        "222",
        ".backup",
        ".incoming",
        "robocopy",
        "move",
        "OCR by Mori.exe",
        'rmdir /s /q "%STAGING%"',
    ]:
        assert needle in text, needle
    print("updater script ok:", script)

    # Once running the staged version, status cleans it up (no loop).
    done = app_update.staged_status(current_version=VERSION)
    assert done["staged"] is False, done
    assert not (app_update.update_root() / VERSION).exists()
    print("post-update cleanup ok")
    print("PASSED")


def _write_tmp(data: bytes) -> Path:
    fd, name = tempfile.mkstemp(suffix=".zip")
    with os.fdopen(fd, "wb") as fh:
        fh.write(data)
    return Path(name)


if __name__ == "__main__":
    main()
