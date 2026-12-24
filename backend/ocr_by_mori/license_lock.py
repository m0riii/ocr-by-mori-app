"""Offline license lock (v0.9.7): 30-day trial, then a one-year
Ed25519-signed .lic file bound to up to 4 device HWIDs
(one company license, valid on any of its listed devices).

The private signing key NEVER ships in the app or repo; it lives
only with Mori, in the separate issuer tool
(backend/scripts/issue_license.py reads it from a path he gives).
Only the public key below is embedded, for offline verification.

Honest limit (told to Mori): fully-offline software cannot stop a
determined crack or clock tampering 100%. This stops casual copying
and gives paying customers a clean activation path.
"""

from __future__ import annotations

import base64
import datetime
import hashlib
import json
import math
import os
import platform
import sys
import uuid
from pathlib import Path

from . import SUPPORT_EMAIL
from .paths import app_data_dir

PRODUCT = "OCR by Mori"
KEY_ID = "mori-2026-1"
# Ed25519 public key (raw 32 bytes, base64). Private half: Mori only.
PUBLIC_KEY_B64 = "duPRKxUpWKhkz+f2ZKWXxd70dtDP5tna+LacbXSsVVc="

TRIAL_DAYS = 30
GRACE_DAYS = 3
WARN_DAYS = (14, 7, 1)
MAX_DEVICES = 4

# v1.0.2 hardening: Windows Registry anchor + future-clock sanity guard.
REG_PATH = r"Software\OCRbyMori"
REG_FIRST_RUN = "first_run"
REG_LAST_SEEN = "last_seen"
# A last_seen further in the future than this is a wrong BIOS clock
# that got written once (e.g. year jumped +2 years), not a rollback:
# it is ignored and healed instead of locking the app expired forever.
MAX_CLOCK_SKEW = datetime.timedelta(days=30)
# A first_run in the future (beyond this grace) is not plausible either.
MAX_FIRST_RUN_FUTURE = datetime.timedelta(days=1)


def _registry_read() -> dict:
    """Read the secondary anchor from HKCU\\Software\\OCRbyMori.

    Graceful no-op off Windows or on any registry error. Kept as a
    module-level function so tests can substitute it.
    """
    if sys.platform != "win32":
        return {}
    try:
        import winreg

        out: dict = {}
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, REG_PATH) as key:
            for name in (REG_FIRST_RUN, REG_LAST_SEEN):
                try:
                    value, _kind = winreg.QueryValueEx(key, name)
                except OSError:
                    continue
                if isinstance(value, str) and value:
                    out[name] = value
        return out
    except Exception:
        return {}


def _registry_write(state: dict) -> None:
    """Mirror first_run / last_seen into the registry (best effort)."""
    if sys.platform != "win32":
        return
    try:
        import winreg

        with winreg.CreateKeyEx(
            winreg.HKEY_CURRENT_USER, REG_PATH, 0, winreg.KEY_SET_VALUE
        ) as key:
            for name in (REG_FIRST_RUN, REG_LAST_SEEN):
                value = state.get(name)
                if isinstance(value, str) and value:
                    winreg.SetValueEx(key, name, 0, winreg.REG_SZ, value)
    except Exception:
        pass


def _now() -> datetime.datetime:
    return datetime.datetime.now(datetime.timezone.utc)


def _parse_iso(raw) -> datetime.datetime | None:
    try:
        dt = datetime.datetime.fromisoformat(str(raw).replace("Z", "+00:00"))
    except Exception:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=datetime.timezone.utc)
    return dt


def machine_hwid() -> str:
    """Stable-ish machine id, hashed. Windows: MachineGuid from the
    registry (survives app reinstall; changes on Windows reinstall).
    Fallback: MAC + hostname. Displayed grouped for emailing."""
    raw = ""
    if sys.platform == "win32":
        try:
            import winreg

            with winreg.OpenKey(
                winreg.HKEY_LOCAL_MACHINE,
                r"SOFTWARE\Microsoft\Cryptography",
            ) as key:
                raw = str(winreg.QueryValueEx(key, "MachineGuid")[0])
        except Exception:
            raw = ""
    if not raw:
        raw = f"{uuid.getnode()}-{platform.node()}"
    digest = hashlib.sha256(f"{PRODUCT}|{raw}".encode()).hexdigest().upper()
    short = digest[:20]
    return "-".join(short[i : i + 4] for i in range(0, 20, 4))


def _state_path() -> Path:
    return app_data_dir() / "license_state.json"


def _license_path() -> Path:
    return app_data_dir() / "license.lic"


def _load_state(now: datetime.datetime) -> dict:
    path = _state_path()
    state: dict = {}
    try:
        state = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(state, dict):
            state = {}
    except Exception:
        state = {}
    reg = _registry_read() or {}
    # first_run: earliest *plausible* value across the JSON state file
    # and the registry anchor, so deleting license_state.json alone
    # cannot restart the 30-day trial.
    first_candidates = []
    for raw in (state.get("first_run"), reg.get(REG_FIRST_RUN)):
        dt = _parse_iso(raw)
        if dt is None or dt.year < 2000:
            continue
        if dt > now + MAX_FIRST_RUN_FUTURE:
            continue  # written while the clock was wildly wrong
        first_candidates.append(dt)
    first = min(first_candidates) if first_candidates else now
    state["first_run"] = first.isoformat()
    # last_seen: latest plausible value (JSON or registry). A value far
    # in the future is ignored/healed instead of locking the app.
    last_candidates = []
    for raw in (state.get("last_seen"), reg.get(REG_LAST_SEEN)):
        dt = _parse_iso(raw)
        if dt is None or dt.year < 2000:
            continue
        if dt > now + MAX_CLOCK_SKEW:
            continue  # wrong future clock reading -> heal, do not lock
        last_candidates.append(dt)
    last = max(last_candidates) if last_candidates else None
    # Clock rolled back well before the last time we ran: do not let
    # the trial stretch; treat "now" as last_seen for trial math.
    rolled_back = bool(last and now < last - datetime.timedelta(days=1))
    effective_now = last if (rolled_back and last) else now
    if last is None or now > last:
        state["last_seen"] = now.isoformat()
    else:
        state["last_seen"] = last.isoformat()
    _save_state(state)
    _registry_write(state)
    return {
        "first_run": first,
        "effective_now": effective_now,
        "clock_rolled_back": rolled_back,
        "raw": state,
    }


def _save_state(state: dict) -> None:
    try:
        path = _state_path()
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(state), encoding="utf-8")
        tmp.replace(path)
    except Exception:
        pass


def canonical_payload(lic: dict) -> bytes:
    """Bytes that are signed: every field except the signature,
    canonical JSON (sorted keys) so issuer and app agree exactly."""
    payload = {k: v for k, v in lic.items() if k != "signature"}
    return json.dumps(
        payload, sort_keys=True, separators=(",", ":"), ensure_ascii=False
    ).encode("utf-8")


def license_hwids(lic: dict) -> list[str]:
    """Device codes in a license: new "hwids" list (max 4) or the
    legacy single "hwid". Normalized, de-duplicated, order kept."""
    raw = lic.get("hwids")
    if not isinstance(raw, list):
        raw = [lic.get("hwid")]
    out: list[str] = []
    for item in raw:
        code = str(item or "").strip().upper()
        if code and code not in out:
            out.append(code)
    return out


def verify_license(lic: dict, hwid: str) -> tuple[bool, str]:
    """(ok, reason). Checks shape, product, HWID (any of up to 4
    listed devices) and Ed25519 sig."""
    if not isinstance(lic, dict):
        return False, "bad_format"
    if lic.get("product") != PRODUCT:
        return False, "wrong_product"
    hwids = license_hwids(lic)
    if not hwids:
        return False, "bad_format"
    if len(hwids) > MAX_DEVICES:
        return False, "too_many_devices"
    if hwid.upper() not in hwids:
        return False, "hwid_mismatch"
    if _parse_iso(lic.get("expires_at")) is None:
        return False, "bad_expiry"
    try:
        signature = base64.b64decode(str(lic.get("signature") or ""))
        from cryptography.hazmat.primitives.asymmetric.ed25519 import (
            Ed25519PublicKey,
        )

        Ed25519PublicKey.from_public_bytes(
            base64.b64decode(PUBLIC_KEY_B64)
        ).verify(signature, canonical_payload(lic))
    except Exception:
        return False, "bad_signature"
    return True, "ok"


def _load_license(hwid: str) -> tuple[dict | None, str | None]:
    path = _license_path()
    if not path.is_file():
        return None, None
    try:
        lic = json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        return None, "bad_format"
    ok, reason = verify_license(lic, hwid)
    return (lic, None) if ok else (None, reason)


def _days_left(end: datetime.datetime, eff: datetime.datetime) -> int:
    """Whole days remaining, rounded UP: 23h left reads as 1 day,
    not 0. Past the end -> 0."""
    seconds = (end - eff).total_seconds()
    return max(0, math.ceil(seconds / 86400)) if seconds > 0 else 0


def _warning(days_left: int, state: dict, period: str) -> int | None:
    """Warn once per threshold (14/7/1) per period. Threshold
    crossing, not exact-day equality: if the app was not opened on
    the exact day, the warning still fires on the next open, and
    the shown record in the state file prevents repeats. Returns
    the real days_left for display."""
    crossed = [m for m in WARN_DAYS if days_left <= m]
    if not crossed:
        return None
    shown_map = state.setdefault("warnings_shown", {})
    if not isinstance(shown_map, dict):
        shown_map = state["warnings_shown"] = {}
    shown = shown_map.setdefault(period, [])
    fresh = [m for m in crossed if m not in shown]
    if not fresh:
        return None
    # One warning now; mark every crossed threshold shown so the
    # next open does not warn again for an older, larger mark.
    shown.extend(fresh)
    _save_state(state)
    return days_left


def license_status(now: datetime.datetime | None = None) -> dict:
    """State for the UI: trial | active | grace | expired.

    licensed: a paid .lic covers this device (active/grace).
    usable: the app may run (trial counts, but is not licensed).
    days_left: in grace, the grace days remaining.
    warning: real days_left, once per 14/7/1 threshold crossed.
    """
    now = now or _now()
    hwid = machine_hwid()
    state = _load_state(now)
    eff = state["effective_now"]
    raw = state["raw"]
    lic, lic_error = _load_license(hwid)

    base = {
        "hwid": hwid,
        "support_email": SUPPORT_EMAIL,
        "clock_rolled_back": state["clock_rolled_back"],
        "license_error": lic_error,
        "max_devices": MAX_DEVICES,
    }
    if lic is not None:
        expires = _parse_iso(lic["expires_at"])
        assert expires is not None
        grace_end = expires + datetime.timedelta(days=GRACE_DAYS)
        if eff <= expires:
            status, days_left = "active", _days_left(expires, eff)
        elif eff <= grace_end:
            status, days_left = "grace", _days_left(grace_end, eff)
        else:
            status, days_left = "expired", 0
        return {
            **base,
            "status": status,
            "licensed": status in ("active", "grace"),
            "usable": status in ("active", "grace"),
            "days_left": days_left,
            "devices": len(license_hwids(lic)),
            "expires_at": lic["expires_at"],
            "warning": (
                _warning(days_left, raw, f"lic:{lic['expires_at']}")
                if status == "active"
                else None
            ),
        }

    trial_end = state["first_run"] + datetime.timedelta(days=TRIAL_DAYS)
    grace_end = trial_end + datetime.timedelta(days=GRACE_DAYS)
    if eff <= trial_end:
        status, days_left = "trial", _days_left(trial_end, eff)
    elif eff <= grace_end:
        status, days_left = "grace", _days_left(grace_end, eff)
    else:
        status, days_left = "expired", 0
    return {
        **base,
        "status": status,
        "licensed": False,
        "usable": status in ("trial", "grace"),
        "days_left": days_left,
        "devices": 0,
        "expires_at": trial_end.isoformat(),
        "warning": (
            _warning(days_left, raw, f"trial:{trial_end.isoformat()}")
            if status == "trial"
            else None
        ),
    }


def install_license(content: str) -> dict:
    """Verify and store a .lic the user picked. Returns status."""
    try:
        lic = json.loads(content)
    except Exception:
        return {"installed": False, "error": "bad_format", **license_status()}
    ok, reason = verify_license(lic, machine_hwid())
    if not ok:
        return {"installed": False, "error": reason, **license_status()}
    path = _license_path()
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".tmp")
        tmp.write_text(
            json.dumps(lic, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        os.replace(tmp, path)
    except Exception:
        return {"installed": False, "error": "write_failed", **license_status()}
    return {"installed": True, "error": None, **license_status()}
