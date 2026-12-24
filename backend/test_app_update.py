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
        "cd /d %TEMP%",
        'taskkill /IM "OCR by Mori.exe" /F',
        'taskkill /IM "ocr-backend.exe" /F',
        "wait_none",
        "move",
        "OCR by Mori.exe",
        "Unblock-File",
        'rmdir /s /q "%STAGING%"',
    ]:
        assert needle in text, needle
    print("updater script ok:", script)

    # Payload updater preference: the NEW version's shipped updater
    # runs, copied out of staging, with paths/PIDs as arguments.
    payload = Path(info["payload_dir"])
    shipped = payload / "updater" / "apply-update.bat"
    shipped.parent.mkdir(parents=True, exist_ok=True)
    marker = b"@echo off\r\nrem updater started shipped-marker " + b"x" * 300
    shipped.write_bytes(marker)
    script2, args2, source2 = app_update.prepare_updater(
        payload_dir=payload,
        staging_dir=Path(info["staging_dir"]),
        install_dir=Path("C:/Users/Mori/OCR by Mori"),
        app_pid=111,
        backend_pid=222,
        run_id="run-1",
    )
    assert source2 == "payload", source2
    assert script2.read_bytes() == marker + b"\r\n"
    assert args2[0] == str(payload) and args2[2].endswith("OCR by Mori")
    assert args2[4:] == ["111", "222", "run-1"], args2
    # LF-only payload (v0.9.4 bug): cmd.exe labels die, so
    # prepare_updater must normalize the copied script to CRLF.
    lf_marker = b"@echo off\nrem updater started lf-marker\n" + b"x" * 300 + b"\n"
    shipped.write_bytes(lf_marker)
    script_lf, _args_lf, source_lf = app_update.prepare_updater(
        payload_dir=payload,
        staging_dir=Path(info["staging_dir"]),
        install_dir=Path("C:/Users/Mori/OCR by Mori"),
        app_pid=111,
        backend_pid=222,
        run_id="run-lf",
    )
    assert source_lf == "payload", source_lf
    lf_out = script_lf.read_bytes()
    assert lf_out.count(b"\n") == lf_out.count(b"\r\n") > 0, lf_out[:200]
    assert b"lf-marker" in lf_out
    print("payload updater CRLF normalization ok")

    # Option 2 payload (v1.0.1+): launcher at the root + app_files/
    # holding the engine and the shipped updater. prepare_updater must
    # find app_files/engine/updater/apply-update.bat instead of falling
    # back to the generated script (v1.0.2 updater bug: log showed
    # "updater source=generated" for an Option 2 release zip).
    shipped.unlink()
    opt2 = payload / "app_files" / "engine" / "updater" / "apply-update.bat"
    opt2.parent.mkdir(parents=True, exist_ok=True)
    opt2_marker = b"@echo off\nrem updater started option2-marker\n" + b"y" * 300 + b"\n"
    opt2.write_bytes(opt2_marker)
    script_o2, args_o2, source_o2 = app_update.prepare_updater(
        payload_dir=payload,
        staging_dir=Path(info["staging_dir"]),
        install_dir=Path("C:/Users/Mori/OCR by Mori"),
        app_pid=111,
        backend_pid=222,
        run_id="run-o2",
    )
    assert source_o2 == "payload", source_o2
    o2_out = script_o2.read_bytes()
    assert o2_out.count(b"\n") == o2_out.count(b"\r\n") > 0, o2_out[:200]
    assert b"option2-marker" in o2_out
    assert args_o2[0] == str(payload) and args_o2[2].endswith("OCR by Mori")
    assert args_o2[4:] == ["111", "222", "run-o2"], args_o2
    print("option 2 payload updater path ok:", opt2)

    # The shipped template in the repo carries the full swap logic
    # and CRLF endings throughout (no bare LF).
    template_bytes = (
        Path(__file__).resolve().parent.parent
        / "updater" / "apply-update.bat"
    ).read_bytes()
    assert template_bytes.count(b"\n") == template_bytes.count(b"\r\n") > 0
    template = template_bytes.decode("utf-8")
    for needle in [
        "updater started", "cd /d %TEMP%",
        'taskkill /IM "OCR by Mori.exe" /F',
        'taskkill /IM "ocr-backend.exe" /F',
        "wait_none", "robocopy", ".backup", ".incoming",
        "tasklist", "%~1", "%~7", "Unblock-File",
    ]:
        assert needle in template, needle
    print("payload updater preference ok")

    # Fallback: payload without any updater -> generated script.
    shipped.unlink(missing_ok=True)
    opt2.unlink(missing_ok=True)
    script3, args3, source3 = app_update.prepare_updater(
        payload_dir=payload,
        staging_dir=Path(info["staging_dir"]),
        install_dir=Path("C:/Users/Mori/OCR by Mori"),
        app_pid=111,
        backend_pid=222,
        run_id="run-2",
    )
    assert source3 == "generated" and args3 == [], (source3, args3)
    assert "taskkill" in script3.read_text(encoding="utf-8")
    print("generated fallback ok")

    # Launch quoting: script AND arg paths contain spaces, so the
    # command must be one string with doubled outer quotes for
    # cmd /c (list form was mangled, updater never started).
    log_path = Path(
        r"C:\Users\MojiX\AppData\Roaming\OCR by Mori\update\apply-update.log"
    )
    cmdline = app_update.updater_command(
        Path(r"C:\Users\MojiX\AppData\Roaming\OCR by Mori\update\apply-update.bat"),
        [r"C:\Users\MojiX\Downloads\OCR by Mori", "111", "run-1"],
        log_path,
    )
    # stderr goes to its OWN file: cmd must not hold apply-update.log
    # locked (the .bat writes its "updater started" marker there).
    expected_stderr = (
        r"C:\Users\MojiX\AppData\Roaming\OCR by Mori\update\apply-update-stderr.log"
    )
    assert app_update.updater_stderr_log(log_path) == Path(expected_stderr)
    assert cmdline == (
        'cmd /c ""C:\\Users\\MojiX\\AppData\\Roaming\\OCR by Mori\\update\\apply-update.bat" '
        '"C:\\Users\\MojiX\\Downloads\\OCR by Mori" 111 run-1 '
        f'2>>"{expected_stderr}""'
    ), cmdline
    assert '2>>"C:\\Users\\MojiX\\AppData\\Roaming\\OCR by Mori\\update\\apply-update.log"' not in cmdline
    assert "apply-update-stderr.log" in cmdline
    print("updater launch quoting + separate stderr ok")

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
