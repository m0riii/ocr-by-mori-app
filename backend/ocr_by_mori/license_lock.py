"""Offline license lock (v0.9.7): 30-day trial, then a one-year
Ed25519-signed .lic file bound to this machine's HWID.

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
    first = _parse_iso(state.get("first_run"))
    last = _parse_iso(state.get("last_seen"))
    if first is None:
        first = now
        state["first_run"] = now.isoformat()
    # Clock rolled back well before the last time we ran: do not let
    # the trial stretch; treat "now" as last_seen for trial math.
    rolled_back = bool(last and now < last - datetime.timedelta(days=1))
    effective_now = last if (rolled_back and last) else now
    if last is None or now > last:
        state["last_seen"] = now.isoformat()
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(state), encoding="utf-8")
        tmp.replace(path)
    except Exception:
        pass
    return {
        "first_run": first,
        "effective_now": effective_now,
        "clock_rolled_back": rolled_back,
    }


def canonical_payload(lic: dict) -> bytes:
    """Bytes that are signed: every field except the signature,
    canonical JSON (sorted keys) so issuer and app agree exactly."""
    payload = {k: v for k, v in lic.items() if k != "signature"}
    return json.dumps(
        payload, sort_keys=True, separators=(",", ":"), ensure_ascii=False
    ).encode("utf-8")


def verify_license(lic: dict, hwid: str) -> tuple[bool, str]:
    """(ok, reason). Checks shape, product, HWID and Ed25519 sig."""
    if not isinstance(lic, dict):
        return False, "bad_format"
    if lic.get("product") != PRODUCT:
        return False, "wrong_product"
    if str(lic.get("hwid") or "").upper() != hwid.upper():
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


def license_status(now: datetime.datetime | None = None) -> dict:
    """State for the UI: trial | active | grace | expired.

    warning: 14/7/1 when days_left crosses those marks (else None),
    so the UI warns at 14, 7 and 1 days remaining.
    """
    now = now or _now()
    hwid = machine_hwid()
    state = _load_state(now)
    eff = state["effective_now"]
    lic, lic_error = _load_license(hwid)

    base = {
        "hwid": hwid,
        "support_email": SUPPORT_EMAIL,
        "clock_rolled_back": state["clock_rolled_back"],
        "license_error": lic_error,
    }
    if lic is not None:
        expires = _parse_iso(lic["expires_at"])
        assert expires is not None
        days_left = (expires - eff).days
        if eff <= expires:
            status = "active"
        elif eff <= expires + datetime.timedelta(days=GRACE_DAYS):
            status = "grace"
        else:
            status = "expired"
        return {
            **base,
            "status": status,
            "licensed": status in ("active", "grace"),
            "days_left": max(days_left, 0),
            "expires_at": lic["expires_at"],
            "warning": _warning(days_left) if status == "active" else None,
        }

    trial_end = state["first_run"] + datetime.timedelta(days=TRIAL_DAYS)
    days_left = (trial_end - eff).days
    if eff <= trial_end:
        status = "trial"
    elif eff <= trial_end + datetime.timedelta(days=GRACE_DAYS):
        status = "grace"
    else:
        status = "expired"
    return {
        **base,
        "status": status,
        "licensed": status in ("trial", "grace"),
        "days_left": max(days_left, 0),
        "expires_at": trial_end.isoformat(),
        "warning": _warning(days_left) if status == "trial" else None,
    }


def _warning(days_left: int) -> int | None:
    for mark in WARN_DAYS:
        if days_left == mark:
            return mark
    return None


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
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(lic, ensure_ascii=False, indent=2), encoding="utf-8")
    os.replace(tmp, path)
    return {"installed": True, "error": None, **license_status()}
