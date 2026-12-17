"""Layout-preserving text view data (v0.9.7).

One page layout = {"v":1, "aspect": w/h, "items":[[x,y,w,h,text,line],...]}
with x/y/w/h normalized 0..1, top-left origin. Stored zlib+JSON in
page_text.layout. Old indexes have no layout -> plain text fallback.
Table lines/logo are NOT in here (word coordinates only), so the
sheet shows text in place, not a photocopy — told to Mori.
"""

from __future__ import annotations

import json
import zlib

LAYOUT_VERSION = 1
MAX_ITEMS = 2500


def make_layout(items: list, aspect: float) -> dict | None:
    clean = []
    for it in items[:MAX_ITEMS]:
        try:
            x, y, w, h = (float(it[0]), float(it[1]), float(it[2]), float(it[3]))
            text = str(it[4]).strip()
            line = int(it[5]) if len(it) > 5 else 0
        except Exception:
            continue
        if not text or w <= 0 or h <= 0:
            continue
        x = min(max(x, 0.0), 1.0)
        y = min(max(y, 0.0), 1.0)
        w = min(w, 1.0 - x)
        h = min(h, 1.0 - y)
        if w <= 0 or h <= 0:
            continue
        clean.append(
            [round(x, 4), round(y, 4), round(w, 4), round(h, 4), text, line]
        )
    if not clean:
        return None
    aspect = float(aspect) if aspect and aspect > 0 else 0.707
    return {"v": LAYOUT_VERSION, "aspect": round(aspect, 4), "items": clean}


def encode_layout(layout: dict | None) -> bytes | None:
    if not layout:
        return None
    raw = json.dumps(layout, ensure_ascii=False, separators=(",", ":")).encode()
    return zlib.compress(raw, 9)


def decode_layout(blob) -> dict | None:
    if not blob:
        return None
    try:
        data = json.loads(zlib.decompress(bytes(blob)).decode("utf-8"))
    except Exception:
        return None
    if not isinstance(data, dict) or data.get("v") != LAYOUT_VERSION:
        return None
    items = data.get("items")
    if not isinstance(items, list) or not items or len(items) > MAX_ITEMS:
        return None
    return data


def excel_layout(rows: list[list[str]]) -> dict | None:
    """Synthetic grid layout for a sheet: columns share the width,
    rows stack top-down. Approximate by design."""
    rows = [r for r in rows if any(c.strip() for c in r)]
    if not rows:
        return None
    cols = max(len(r) for r in rows)
    if cols == 0:
        return None
    # Column width by longest cell (capped), normalized.
    weights = []
    for c in range(cols):
        longest = max((len(r[c]) if c < len(r) else 0) for r in rows)
        weights.append(min(max(longest, 4), 40))
    total_w = sum(weights)
    xs, acc = [], 0.02
    for wgt in weights:
        xs.append(acc)
        acc += 0.96 * wgt / total_w
    row_h = min(0.9 / max(len(rows), 1), 0.035)
    items = []
    for r_i, row in enumerate(rows):
        y = 0.03 + r_i * row_h
        if y > 0.97:
            break
        for c_i, cell in enumerate(row):
            text = cell.strip()
            if not text:
                continue
            w = 0.96 * weights[c_i] / total_w
            items.append([xs[c_i], y, w * 0.95, row_h * 0.8, text, r_i])
    return make_layout(items, aspect=1.414)


def ketab_page_layout(page) -> dict | None:
    """Best-effort layout from a Ketab analysed page.

    Ketab is not installed in the dev env, so its exact bbox shape is
    unconfirmed: probe the common attribute names defensively and
    return None (plain-text fallback) when coordinates are absent.
    Coordinates may be pixels (normalized by page size) or 0..1.
    """
    lines = []
    try:
        lines = list(page.in_order())
    except Exception:
        return None
    page_w = _num(page, ("width", "w", "page_width"))
    page_h = _num(page, ("height", "h", "page_height"))
    size = getattr(page, "size", None)
    if (not page_w or not page_h) and isinstance(size, (list, tuple)) and len(size) >= 2:
        page_w, page_h = float(size[0]), float(size[1])

    raw_items = []
    for line_id, line in enumerate(lines):
        role = str(getattr(line, "role", "")).lower()
        if "pagenum" in role or "page_number" in role or "header" in role:
            continue
        words = getattr(line, "words", None)
        units = list(words) if words else [line]
        for unit in units:
            text = str(getattr(unit, "text", "") or "").strip()
            box = _box_of(unit) or _box_of(line)
            if text and box:
                raw_items.append((box, text, line_id))
    if not raw_items:
        return None

    max_x = max(b[2] for b, _, _ in raw_items)
    max_y = max(b[3] for b, _, _ in raw_items)
    norm_w = page_w or (max_x if max_x > 1.5 else 1.0)
    norm_h = page_h or (max_y if max_y > 1.5 else 1.0)
    items = [
        [b[0] / norm_w, b[1] / norm_h, (b[2] - b[0]) / norm_w,
         (b[3] - b[1]) / norm_h, text, line_id]
        for b, text, line_id in raw_items
    ]
    aspect = (norm_w / norm_h) if norm_h else 0.707
    return make_layout(items, aspect)


def _num(obj, names) -> float | None:
    for name in names:
        v = getattr(obj, name, None)
        if isinstance(v, (int, float)) and v > 0:
            return float(v)
    return None


def _box_of(obj) -> tuple[float, float, float, float] | None:
    for name in ("bbox", "box", "rect", "coordinates", "bounds"):
        v = getattr(obj, name, None)
        if callable(v):
            try:
                v = v()
            except Exception:
                continue
        if isinstance(v, (list, tuple)) and len(v) >= 4:
            try:
                x0, y0, x1, y1 = (float(v[0]), float(v[1]), float(v[2]), float(v[3]))
            except Exception:
                continue
            if x1 > x0 and y1 > y0:
                return x0, y0, x1, y1
        if v is not None and not isinstance(v, (list, tuple)):
            got = _box_of(v)
            if got:
                return got
    x0 = _num(obj, ("x0", "left", "x_min"))
    y0 = _num(obj, ("y0", "top", "y_min"))
    x1 = _num(obj, ("x1", "right", "x_max"))
    y1 = _num(obj, ("y1", "bottom", "y_max"))
    if None not in (x0, y0, x1, y1) and x1 > x0 and y1 > y0:  # type: ignore[operator]
        return x0, y0, x1, y1  # type: ignore[return-value]
    return None
