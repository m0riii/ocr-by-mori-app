"""OCR by Mori — clean Persian PDF-to-EPUB desktop app, Ketab OCR engine.

v0.6: Flutter UI + this Python backend sidecar (JSON lines over
stdin/stdout, see backend_main.py). The engine/archive/indexer/search
modules are carried over from v0.5 unchanged.
"""

# App version. Versioning rule (Mori, 2026-12-09): the first release is
# v0.1, then go up in order (0.2, 0.3, ...) — NEVER jump straight to v1.0.
__version__ = "1.0.3"
APP_VERSION = __version__

# Ketab OCR engine version bundled with this build (kept in sync with
# requirements.txt; the check-engine workflow bumps both together).
ENGINE_VERSION = "1.8.1"

# Ketab OCR reader model version used by the bundled engine.
MODEL_VERSION = "v10"

APP_NAME = "OCR by Mori"
REPO = "m0riii/ocr-by-mori-app"
SUPPORT_EMAIL = "mori.jacobi@gmail.com"
