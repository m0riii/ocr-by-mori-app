"""v0.9.7 tests: license lock + layout storage (no OCR models).

Run: python test_license_layout.py
Ed25519 checks need `cryptography` (bundled dep); skipped with a
message when it is not installed in the dev env.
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
os.environ["OCR_BY_MORI_DATA_DIR"] = tempfile.mkdtemp(prefix="ocr-lic-")

from ocr_by_mori import layout as layout_mod  # noqa: E402
from ocr_by_mori import license_lock  # noqa: E402
from ocr_by_mori import engine  # noqa: E402
from ocr_by_mori.search_index import SearchIndex  # noqa: E402


def test_layout_roundtrip() -> None:
    lay = layout_mod.make_layout(
        [[0.1, 0.1, 0.2, 0.03, "سند", 0], [0.6, 0.1, 0.2, 0.03, "۱۵۰۰", 0]],
        aspect=0.707,
    )
    assert lay and len(lay["items"]) == 2
    assert layout_mod.decode_layout(layout_mod.encode_layout(lay)) == lay
    assert layout_mod.decode_layout(b"garbage") is None
    assert layout_mod.decode_layout(None) is None
    grid = layout_mod.excel_layout([["نام", "مبلغ"], ["دومان", "1500"]])
    assert grid and len(grid["items"]) == 4, grid
    print("layout roundtrip ok")


def test_layout_storage_and_old_index() -> None:
    tmp = Path(tempfile.mkdtemp())
    idx = SearchIndex(tmp / "index.db")
    lay = layout_mod.make_layout([[0.1, 0.1, 0.3, 0.03, "بانک", 0]], 0.707)
    fid = idx.register_file("/a.pdf", 1, 1.0)
    idx.store_indexed_text(fid, ["بانک ملت"], page_layouts=[lay])
    pages = idx.get_file_text(fid)
    assert pages[0]["layout"]["items"][0][4] == "بانک", pages
    # Old index row without layout -> None (plain fallback).
    fid2 = idx.register_file("/b.pdf", 1, 1.0)
    idx.store_indexed_text(fid2, ["متن قدیمی"])
    assert idx.get_file_text(fid2)[0]["layout"] is None
    # Lazy backfill on open fills old rows, text untouched.
    idx.set_page_layouts(fid2, [lay])
    pages2 = idx.get_file_text(fid2)
    assert pages2[0]["layout"]["items"][0][4] == "بانک", pages2
    assert pages2[0]["text"] == "متن قدیمی"
    print("layout storage ok")


def test_ketab_layout_probe() -> None:
    class Line:
        text = "سند رسید"
        role = "body"
        bbox = (100, 50, 500, 90)

    class Page:
        width, height = 1000, 1400

        def in_order(self):
            return [Line()]

    lay = layout_mod.ketab_page_layout(Page())
    assert lay and lay["items"][0][4] == "سند رسید", lay
    assert abs(lay["items"][0][0] - 0.1) < 1e-6

    class Bare:
        text, role = "بدون مختصات", "body"

    class BarePage:
        def in_order(self):
            return [Bare()]

    assert layout_mod.ketab_page_layout(BarePage()) is None
    print("ketab layout probe ok")


def test_scan_page_layout_backfill() -> None:
    """Old scanned page: no embedded text, so layout comes from
    single-page OCR line boxes and is cached per page."""
    import types

    class Line:
        text, role, box = "قبض برق قم", "body", (100, 50, 500, 90)

    class Page:
        width, height = 1000, 1400

        def in_order(self):
            return [Line()]

    calls = {}

    def fake_convert(src, tmp, title=None, models=None, pages=None):
        calls["pages"] = pages
        return types.SimpleNamespace(pages=[Page()])

    ketab = types.ModuleType("ketab_ocr")
    book = types.ModuleType("ketab_ocr.book")
    book.convert = fake_convert
    ketab.book = book
    old = {k: sys.modules.get(k) for k in ("ketab_ocr", "ketab_ocr.book")}
    sys.modules["ketab_ocr"] = ketab
    sys.modules["ketab_ocr.book"] = book
    old_load = engine.load_models
    engine.load_models = lambda status_cb=None: object()
    try:
        lay = engine.ocr_page_layout(Path("/binder.pdf"), 7)
    finally:
        engine.load_models = old_load
        for k, v in old.items():
            if v is None:
                sys.modules.pop(k, None)
            else:
                sys.modules[k] = v
    assert calls["pages"] == [7], calls  # one page, not the binder
    assert lay and lay["items"][0][4] == "قبض برق قم", lay
    tmp = Path(tempfile.mkdtemp())
    idx = SearchIndex(tmp / "index.db")
    fid = idx.register_file("/binder.pdf", 1, 1.0)
    idx.store_indexed_text(fid, ["صفحه یک", "صفحه دو"])
    assert idx.get_page_layout(fid, 2) is None
    idx.set_page_layout(fid, 2, lay)
    assert idx.get_page_layout(fid, 2)["items"][0][4] == "قبض برق قم"
    assert idx.get_page_layout(fid, 1) is None
    print("scan page layout backfill ok")


def test_trial_and_expiry() -> None:
    now = datetime.datetime.now(datetime.timezone.utc)
    st = license_lock.license_status(now)
    assert st["status"] == "trial" and st["days_left"] == 30, st
    assert st["licensed"] is False and st["usable"] is True, st
    # 23h before trial end -> 1 day left (ceil), warning fires once.
    almost = now + datetime.timedelta(days=29, hours=1)
    st = license_lock.license_status(almost)
    assert st["days_left"] == 1 and st["warning"] == 1, st
    assert license_lock.license_status(almost)["warning"] is None
    assert st["hwid"] and st["support_email"]
    later = now + datetime.timedelta(days=31)
    st = license_lock.license_status(later)
    assert st["status"] == "grace" and st["days_left"] == 2, st
    much_later = now + datetime.timedelta(days=40)
    assert license_lock.license_status(much_later)["status"] == "expired"
    print("trial/grace/expired ok")


def test_license_verify() -> None:
    try:
        from cryptography.hazmat.primitives.asymmetric.ed25519 import (
            Ed25519PrivateKey,
        )
    except ImportError:
        print("license verify: cryptography missing locally, skipped")
        return
    # Sign with a throwaway key and point the verifier at it, so the
    # real private key is never needed in tests.
    import base64

    private = Ed25519PrivateKey.generate()
    pub = private.public_key().public_bytes_raw()
    old = license_lock.PUBLIC_KEY_B64
    license_lock.PUBLIC_KEY_B64 = base64.b64encode(pub).decode()
    try:
        now = datetime.datetime.now(datetime.timezone.utc)
        lic = {
            "license_id": "t1",
            "product": license_lock.PRODUCT,
            "hwids": ["AAAA-BBBB-CCCC-DDDD-EEEE", license_lock.machine_hwid(),
                      "FFFF-0000-1111-2222-3333", "4444-5555-6666-7777-8888"],
            "issued_at": now.isoformat(),
            "expires_at": (now + datetime.timedelta(days=365)).isoformat(),
            "version": 1,
            "key_id": license_lock.KEY_ID,
        }
        lic["signature"] = base64.b64encode(
            private.sign(license_lock.canonical_payload(lic))
        ).decode()
        ok, reason = license_lock.verify_license(lic, license_lock.machine_hwid())
        assert ok, reason
        # Tampered expiry -> bad signature.
        bad = dict(lic, expires_at=(now + datetime.timedelta(days=9999)).isoformat())
        assert license_lock.verify_license(bad, license_lock.machine_hwid())[0] is False
        # Wrong machine -> hwid mismatch.
        assert license_lock.verify_license(lic, "AAAA-BBBB")[1] == "hwid_mismatch"
        # Any of the 4 listed devices verifies; a 5th is rejected.
        assert license_lock.verify_license(
            lic, "aaaa-bbbb-cccc-dddd-eeee")[0] is True
        five = dict(lic, hwids=lic["hwids"] + ["9999-9999-9999-9999-9999"])
        five["signature"] = base64.b64encode(
            private.sign(license_lock.canonical_payload(five))).decode()
        assert license_lock.verify_license(
            five, license_lock.machine_hwid())[1] == "too_many_devices"
        # Install + status active; corrupt file rejected.
        r = license_lock.install_license(json.dumps(lic))
        assert r["installed"] and r["status"] == "active", r
        r = license_lock.install_license("{not json")
        assert r["installed"] is False
    finally:
        license_lock.PUBLIC_KEY_B64 = old
    print("license verify ok")


if __name__ == "__main__":
    test_layout_roundtrip()
    test_layout_storage_and_old_index()
    test_ketab_layout_probe()
    test_scan_page_layout_backfill()
    test_trial_and_expiry()
    test_license_verify()
    print("LICENSE+LAYOUT TESTS PASSED")
