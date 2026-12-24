"""v1.0.2 tests: license_lock hardening.

- registry anchor (mocked; no real registry access) keeps the earliest
  plausible first_run so deleting license_state.json alone cannot reset
  the 30-day trial
- wrong future BIOS clock (last_seen +2 years) is healed instead of
  locking the app expired forever
- small clock rollbacks are still detected
- first_run written in a wildly wrong future is ignored

Run: python3 backend/test_license_hardening.py
"""

from __future__ import annotations

import datetime
import json
import os
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
os.environ["OCR_BY_MORI_DATA_DIR"] = tempfile.mkdtemp(prefix="ocr-lic-hard-")

from ocr_by_mori import license_lock  # noqa: E402

UTC = datetime.timezone.utc


class FakeRegistry:
    def __init__(self, initial: dict | None = None) -> None:
        self.data: dict = dict(initial or {})
        self.writes = 0

    def read(self) -> dict:
        return dict(self.data)

    def write(self, state: dict) -> None:
        self.writes += 1
        for name in (license_lock.REG_FIRST_RUN, license_lock.REG_LAST_SEEN):
            value = state.get(name)
            if isinstance(value, str) and value:
                self.data[name] = value


def use_registry(reg: FakeRegistry):
    old_read, old_write = license_lock._registry_read, license_lock._registry_write
    license_lock._registry_read = reg.read
    license_lock._registry_write = reg.write
    return old_read, old_write


def state_file() -> Path:
    return license_lock._state_path()


def write_state(**fields) -> None:
    path = state_file()
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(fields), encoding="utf-8")


def cleanup() -> None:
    for name in ("license_state.json", "license.lic"):
        p = license_lock._state_path().parent / name
        try:
            p.unlink()
        except FileNotFoundError:
            pass


def test_registry_is_non_windows_safe() -> None:
    # On this dev box (not win32) the real registry helpers must not raise.
    assert isinstance(license_lock._registry_read(), dict)
    license_lock._registry_write({"first_run": "x", "last_seen": "y"})
    print("registry helpers graceful off-Windows ok")


def test_registry_earliest_first_run() -> None:
    cleanup()
    now = datetime.datetime.now(UTC)
    reg = FakeRegistry()
    old = use_registry(reg)
    try:
        # Day 1: fresh trial; mirrored to registry.
        st = license_lock.license_status(now)
        assert st["status"] == "trial" and st["days_left"] == 30, st
        assert reg.data.get("first_run") and reg.data.get("last_seen"), reg.data

        # User deletes only license_state.json 10 days later.
        day10 = now + datetime.timedelta(days=10)
        state_file().unlink()
        st = license_lock.license_status(day10)
        assert st["status"] == "trial" and st["days_left"] == 20, st

        # Even if a newer state exists, the earliest plausible first_run
        # (registry day 1) wins over the JSON one (day 10).
        write_state(first_run=day10.isoformat(), last_seen=day10.isoformat())
        st = license_lock.license_status(day10)
        assert st["status"] == "trial" and st["days_left"] == 20, st
        print("registry earliest first_run ok")
    finally:
        license_lock._registry_read, license_lock._registry_write = old


def test_future_clock_poison_heals() -> None:
    cleanup()
    now = datetime.datetime.now(UTC)
    reg = FakeRegistry()
    old = use_registry(reg)
    try:
        first = now - datetime.timedelta(days=10)
        poisoned = now + datetime.timedelta(days=730)
        write_state(first_run=first.isoformat(), last_seen=poisoned.isoformat())
        reg.data = {
            license_lock.REG_FIRST_RUN: first.isoformat(),
            license_lock.REG_LAST_SEEN: poisoned.isoformat(),
        }
        st = license_lock.license_status(now)
        assert st["clock_rolled_back"] is False, st
        assert st["status"] == "trial" and st["days_left"] == 20, st
        # Healed: last_seen is back to now, not stuck in the future.
        saved = json.loads(state_file().read_text(encoding="utf-8"))
        assert saved["last_seen"] == now.isoformat(), saved
        assert reg.data[license_lock.REG_LAST_SEEN] == now.isoformat()
        # Next run advances normally instead of expiring forever.
        day12 = now + datetime.timedelta(days=2)
        st = license_lock.license_status(day12)
        assert st["status"] == "trial" and st["days_left"] == 18, st
        print("future-clock poison heals ok")
    finally:
        license_lock._registry_read, license_lock._registry_write = old


def test_small_rollback_still_detected() -> None:
    cleanup()
    now = datetime.datetime.now(UTC)
    reg = FakeRegistry()
    old = use_registry(reg)
    try:
        first = now - datetime.timedelta(days=10)
        last = now + datetime.timedelta(days=3)  # within MAX_CLOCK_SKEW
        write_state(first_run=first.isoformat(), last_seen=last.isoformat())
        reg.data = {
            license_lock.REG_FIRST_RUN: first.isoformat(),
            license_lock.REG_LAST_SEEN: last.isoformat(),
        }
        st = license_lock.license_status(now)
        assert st["clock_rolled_back"] is True, st
        # 30 - 10 - 3 = 17 days left (rollback did not stretch the trial).
        assert st["days_left"] == 17, st
        print("small rollback detection ok")
    finally:
        license_lock._registry_read, license_lock._registry_write = old


def test_future_first_run_ignored() -> None:
    cleanup()
    now = datetime.datetime.now(UTC)
    reg = FakeRegistry()
    old = use_registry(reg)
    try:
        future = now + datetime.timedelta(days=730)
        write_state(first_run=future.isoformat(), last_seen=future.isoformat())
        st = license_lock.license_status(now)
        assert st["status"] == "trial" and st["days_left"] == 30, st
        saved = json.loads(state_file().read_text(encoding="utf-8"))
        assert saved["first_run"] == now.isoformat(), saved
        print("future first_run ignored ok")
    finally:
        license_lock._registry_read, license_lock._registry_write = old


if __name__ == "__main__":
    test_registry_is_non_windows_safe()
    test_registry_earliest_first_run()
    test_future_clock_poison_heals()
    test_small_rollback_still_detected()
    test_future_first_run_ignored()
    print("LICENSE HARDENING TESTS PASSED")
