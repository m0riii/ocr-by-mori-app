"""App data / settings / resource paths (Windows, macOS, Linux)."""

from __future__ import annotations

import json
import os
import sys
from pathlib import Path


def app_data_dir() -> Path:
    """Per-user writable directory for settings + archive.

    OCR_BY_MORI_DATA_DIR overrides it (tests / portable runs). The
    directory is shared with the v0.5 app, so settings, archive and the
    search index carry over to v0.6 unchanged.
    """
    override = os.environ.get("OCR_BY_MORI_DATA_DIR")
    if override:
        return Path(override)
    if sys.platform == "win32":
        base = Path(os.environ.get("APPDATA", Path.home() / "AppData" / "Roaming"))
        return base / "OCR by Mori"
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Application Support" / "OCR by Mori"
    return Path.home() / ".local" / "share" / "ocr-by-mori"


def resource_base() -> Path:
    """Directory holding bundled read-only resources (fonts, models).

    Inside a PyInstaller build this is sys._MEIPASS; v0.9.7+ ships
    ketab_models/ inside engine/ next to the backend exe, older
    layouts had it next to the Flutter exe — all are checked.
    When running from source it is the backend/ folder (one level
    above this file's package).
    """
    if getattr(sys, "frozen", False):
        exe_dir = Path(sys.executable).resolve().parent
        for cand in (exe_dir, exe_dir / "engine", exe_dir.parent):
            if (cand / "ketab_models").is_dir():
                return cand
        if hasattr(sys, "_MEIPASS"):
            return Path(sys._MEIPASS)
        return exe_dir
    return Path(__file__).resolve().parents[1]


def _load_json(path: Path, default: dict) -> dict:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else dict(default)
    except Exception:
        return dict(default)


def _save_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
    tmp.replace(path)


# Keys match what earlier UIs wrote (theme / github_token /
# engine_update*), so an existing settings.json keeps working.
# "appearance" was a legacy default that nothing read; it is
# migrated on load. The update check runs automatically every
# 10 days (no toggle); only its timestamp is stored.
DEFAULT_SETTINGS = {
    "theme": "light",  # "light" | "dark" (default light)
    "language": "fa",  # "fa" | "en"
    "last_update_check": "",  # ISO timestamp of the last 10-day check
    "github_token": "",
    # Session restore: reopen where Mori left off.
    "last_query": "",
    "last_selected_path": "",
    "last_selected_page": 1,
    # Fixed sender name shown to LocalSend devices (editable in the
    # send dialog, pencil icon); never random like LocalSend's own.
    "localsend_alias": "OCR by Mori",
    # Ketab package version whose models were last downloaded in-app.
    # The bundled engine *code* may be older; this stops the update
    # check from offering the same model update forever.
    "engine_models_version": "",
    "engine_version_installed": "",  # legacy name for the same thing
    # Downloaded ketab-ocr *code* installed in-app under
    # app_data/engine/<version>/ (full engine update). Previous kept
    # for rollback if the new code fails to import at startup.
    "engine_code_version": "",
    "engine_code_previous": "",
    "engine_code_error": "",
    "model_version_installed": "",
}


def load_settings() -> dict:
    settings = _load_json(app_data_dir() / "settings.json", DEFAULT_SETTINGS)
    merged = dict(DEFAULT_SETTINGS)
    merged.update(settings)
    # Migrate the legacy key: engine_version_installed was only ever
    # written after a successful in-app model download, so it is
    # exactly the models version (existing installs must not be
    # offered the same update again).
    if not merged.get("engine_models_version") and settings.get(
        "engine_version_installed"
    ):
        merged["engine_models_version"] = settings["engine_version_installed"]
    if "theme" not in settings and settings.get("appearance") in ("light", "dark"):
        merged["theme"] = settings["appearance"]
    # Legacy auto-update keys are dropped: the check is automatic
    # every 10 days now, with no toggle.
    if not merged.get("last_update_check") and settings.get("last_auto_check"):
        merged["last_update_check"] = settings["last_auto_check"]
    for legacy in ("auto_update", "auto_check_updates", "last_auto_check"):
        merged.pop(legacy, None)
    return merged


def save_settings(settings: dict) -> None:
    _save_json(app_data_dir() / "settings.json", settings)
