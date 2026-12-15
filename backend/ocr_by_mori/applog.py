"""Central app log — «یه بخش لاگ اصلا لازم بود برای برنامه» (Mori,
2026-12-15): when something breaks, the log must say where.

One file, ``<app data>/app.log``, timestamped tagged lines, rotated
at ~1 MB keeping one backup (``app.log.1``). Logging NEVER raises and
never writes to stdout (stdout is the UI protocol). No secrets, no
file contents, no tokens — paths, versions, counts and errors only.

The transfer diagnostic log (transfer.log) and the updater log
(update/apply-update.log) keep their own files; key transfer errors
are mirrored here, and ``read_logs`` returns all three, labelled, for
the Settings «لاگ برنامه» viewer.
"""

from __future__ import annotations

import threading
import time
import traceback
from pathlib import Path

from .paths import app_data_dir

_MAX_BYTES = 1024 * 1024  # rotate at ~1 MB, keep one backup
_lock = threading.Lock()


def app_log_path() -> Path:
    return app_data_dir() / "app.log"


def transfer_log_path() -> Path:
    return app_data_dir() / "transfer.log"


def update_log_path() -> Path:
    return app_data_dir() / "update" / "apply-update.log"


def _rotate(path: Path) -> None:
    try:
        if path.exists() and path.stat().st_size > _MAX_BYTES:
            backup = path.with_name(path.name + ".1")
            backup.unlink(missing_ok=True)
            path.replace(backup)
    except OSError:
        pass


def log(tag: str, message: str, level: str = "INFO") -> None:
    """Append one timestamped line. Never raises."""
    try:
        path = app_log_path()
        stamp = time.strftime("%Y-%m-%dT%H:%M:%S")
        text = str(message).replace("\r", " ").strip()
        with _lock:
            path.parent.mkdir(parents=True, exist_ok=True)
            _rotate(path)
            with path.open("a", encoding="utf-8") as fh:
                fh.write(f"{stamp} [{level}] [{tag}] {text}\n")
    except Exception:
        pass


def info(tag: str, message: str) -> None:
    log(tag, message, "INFO")


def warn(tag: str, message: str) -> None:
    log(tag, message, "WARN")


def error(tag: str, message: str) -> None:
    log(tag, message, "ERROR")


def exception(tag: str, message: str, exc: BaseException | None = None) -> None:
    """Log an error with its traceback (current exception if omitted)."""
    try:
        if exc is not None:
            tb = "".join(
                traceback.format_exception(type(exc), exc, exc.__traceback__)
            )
        else:
            tb = traceback.format_exc()
    except Exception:
        tb = ""
    log(tag, f"{message}: {exc!r}" if exc is not None else message, "ERROR")
    if tb and "NoneType: None" not in tb:
        for line in tb.rstrip().splitlines():
            log(tag, f"  {line}", "ERROR")


def _tail(path: Path, lines: int) -> str:
    try:
        if not path.is_file():
            return "(empty / not created yet)"
        text = path.read_text(encoding="utf-8", errors="replace")
    except OSError as exc:
        return f"(could not read: {exc})"
    rows = text.splitlines()
    if not rows:
        return "(empty)"
    return "\n".join(rows[-lines:])


def read_logs(lines: int = 300) -> dict:
    """Tail of all three logs, labelled, for the Settings viewer."""
    try:
        lines = max(10, min(int(lines or 300), 5000))
    except (TypeError, ValueError):
        lines = 300
    sections = [
        ("app.log", app_log_path()),
        ("transfer.log", transfer_log_path()),
        ("apply-update.log", update_log_path()),
    ]
    parts = []
    for name, path in sections:
        parts.append(f"===== {name} ({path}) =====\n{_tail(path, lines)}")
    return {
        "text": "\n\n".join(parts),
        "paths": {name: str(path) for name, path in sections},
        "lines": lines,
    }


def clear_logs() -> dict:
    """Empty app.log (+backup) and transfer.log. The updater log is
    kept: it is the only record of the last install attempt."""
    cleared = []
    with _lock:
        for path in (
            app_log_path(),
            app_log_path().with_name("app.log.1"),
            transfer_log_path(),
        ):
            try:
                if path.exists():
                    path.write_text("", encoding="utf-8")
                    cleared.append(path.name)
            except OSError:
                pass
    info("log", "logs cleared from Settings")
    return {"cleared": True, "files": cleared}
