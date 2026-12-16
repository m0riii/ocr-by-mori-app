# -*- mode: python ; coding: utf-8 -*-
"""PyInstaller spec for the OCR by Mori v0.6 backend sidecar.

Build (from backend/):  pyinstaller ocr_backend.spec
Produces dist/ocr-backend/ocr-backend.exe (onedir). The release zip
places ocr-backend.exe + its _internal/ folder next to the Flutter
exe, with ketab_models/ beside them (paths.resource_base finds it).
Models are NOT embedded in the backend: they ship as a plain folder
in the zip, shared and replaceable.
"""

import sys

from PyInstaller.utils.hooks import collect_all

block_cipher = None

datas = []
binaries = []
tmp_ret = collect_all("watchdog")
datas += tmp_ret[0]
binaries += tmp_ret[1]
tmp_ret = collect_all("cryptography")
datas += tmp_ret[0]
binaries += tmp_ret[1]
tmp_ret = collect_all("openpyxl")
datas += tmp_ret[0]
binaries += tmp_ret[1]

hiddenimports = [
    "ketab_ocr",
    "ketab_ocr.book",
    "ketab_ocr.book.analyze",
    "ketab_ocr.book.book_rules",
    "ketab_ocr.book.convert",
    "ketab_ocr.book.couplets",
    "ketab_ocr.book.english",
    "ketab_ocr.book.epub",
    "ketab_ocr.book.layout_detector",
    "ketab_ocr.book.page",
    "ketab_ocr.book.render",
    "ketab_ocr.book.roles",
    "ketab_ocr.book.searchable_pdf",
    "ketab_ocr.book.source",
    "ketab_ocr.book.text_lines",
    "ketab_ocr.book.toc",
    "ketab_ocr.ocr",
    "ketab_ocr.bidi",
    "onnxruntime",
    "onnxruntime.capi",
    "cv2",
    "pypdfium2",
    "pypdfium2.raw",
    "PIL",
    "numpy",
    "huggingface_hub",
    "pyclipper",
    "lxml",
    "pikepdf",
    "cryptography",
    "cryptography.hazmat.primitives.asymmetric.rsa",
    "cryptography.x509",
    "openpyxl",
    "openpyxl.cell._writer",
]

a = Analysis(
    ["backend_main.py"],
    pathex=["."],
    binaries=binaries,
    datas=datas,
    hiddenimports=hiddenimports,
    hookspath=[],
    hooksconfig={},
    runtime_hooks=[],
    excludes=["torch", "tensorflow", "matplotlib", "scipy", "pandas", "IPython",
              "customtkinter", "tkinterdnd2", "tkinter"],
    noarchive=False,
)
pyz = PYZ(a.pure, a.zipped_data, cipher=block_cipher)

exe = EXE(
    pyz,
    a.scripts,
    [],
    exclude_binaries=True,
    name="ocr-backend",
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=False,
    # Console subsystem: the UI talks JSON lines over stdin/stdout.
    # The Flutter app spawns it with no visible window.
    console=True,
    disable_windowed_traceback=False,
    argv_emulation=False,
    target_arch=None,
    codesign_identity=None,
    entitlements_file=None,
)
coll = COLLECT(
    exe,
    a.binaries,
    a.datas,
    strip=False,
    upx=False,
    upx_exclude=[],
    name="ocr-backend",
)
