"""Source-PDF registry and highlighted page renders for the verify UI.

To render hover previews we must keep the source PDFs reachable for the life of
the process. Uploaded files are saved straight into a private temp dir; files
on disk would be referenced in place. A random doc_id keeps real paths out of
URLs and API responses.
"""
from __future__ import annotations

import atexit
import collections
import contextlib
import io
import os
import shutil
import tempfile
import threading
import uuid
from functools import lru_cache

import pypdfium2 as pdfium
from PIL import Image, ImageDraw

from extract_policies import PDFIUM_LOCK

DOC_DIR = tempfile.mkdtemp(prefix="pdfxl_docs_")
# Don't leave copies of uploaded PDFs behind when the app closes.
atexit.register(lambda: cleanup())

_REGISTRY: dict[str, str] = {}
_LOCK = threading.Lock()
# doc_id → number of renders currently reading it. A pinned doc is never evicted,
# so a registration burst can't delete a PDF out from under an in-flight render.
_INUSE: collections.Counter = collections.Counter()
# Cap the registry so a long-running session can't accumulate unbounded
# uploaded-PDF copies; evicting the oldest just disables its hover preview.
MAX_DOCS = 500

# Preview render settings (PDF points → pixels).
_SCALE = 3.0   # render resolution
_PAD_X = 70    # context kept left/right of the value, in points
_PAD_Y = 26    # context kept above/below the value, in points


def cleanup() -> None:
    shutil.rmtree(DOC_DIR, ignore_errors=True)


def new_upload_path() -> tuple[str, str]:
    """(doc_id, path) for an upload to be saved straight into the registry dir."""
    doc_id = uuid.uuid4().hex
    return doc_id, os.path.join(DOC_DIR, doc_id + ".pdf")


def register(path: str, doc_id: str | None = None) -> str:
    """Register a PDF for later preview and return its doc_id."""
    doc_id = doc_id or uuid.uuid4().hex
    with _LOCK:
        _REGISTRY[doc_id] = os.path.abspath(path)
        while len(_REGISTRY) > MAX_DOCS:
            # Evict oldest-first, but skip anything a render is holding: both the
            # pin and this check happen under _LOCK, so a doc we pass over here
            # cannot start being used before we unlink it.
            old_id = next((d for d in _REGISTRY if d not in _INUSE), None)
            if old_id is None:
                # Everything is pinned (bounded by in-flight requests). Stay over
                # cap for now; the next registration trims once renders finish.
                break
            old_path = _REGISTRY.pop(old_id)
            if old_path.startswith(DOC_DIR):
                with contextlib.suppress(OSError):
                    os.unlink(old_path)
    return doc_id


@contextlib.contextmanager
def _doc_path(doc_id: str):
    """Resolve doc_id → path, pinning it against eviction. KeyError if unknown."""
    with _LOCK:
        path = _REGISTRY.get(doc_id)
        if not path or not os.path.isfile(path):
            raise KeyError(doc_id)
        _INUSE[doc_id] += 1
    try:
        yield path
    finally:
        with _LOCK:
            _INUSE[doc_id] -= 1
            if _INUSE[doc_id] <= 0:
                del _INUSE[doc_id]


@lru_cache(maxsize=8)
def _render_page(doc_id: str, page_no: int) -> Image.Image:
    """Render a full PDF page to a PIL image (cached; treat result as read-only)."""
    # PDFIUM_LOCK must cover the whole open→render→close sequence. lru_cache does
    # NOT hold a lock while the wrapped body runs, so on a cache miss every
    # in-flight request thread enters here at once — and the verify modal fires
    # one /api/render-page per page simultaneously. pdfium is not thread-safe;
    # unsynchronized access segfaults the process during page teardown.
    with _doc_path(doc_id) as path, PDFIUM_LOCK:
        pdf = pdfium.PdfDocument(path)
        try:
            if not 0 <= page_no < len(pdf):
                raise IndexError(f"Page {page_no + 1} does not exist")
            page = pdf[page_no]
            if hasattr(page, "render_topil"):
                return page.render_topil(scale=_SCALE).convert("RGB")
            return page.render(scale=_SCALE).to_pil().convert("RGB")
        finally:
            pdf.close()


def _clamp_box(x0, y0, x1, y1, w, h, inset=2):
    """Keep a highlight rectangle's outline fully inside the canvas.

    ImageDraw draws the outline centered on the given coordinates, so a box
    flush with the image edge gets half its border clipped off. Nudging the
    coordinates inward by ``inset`` keeps the full border visible.
    """
    x0 = max(inset, min(x0, w - inset))
    x1 = max(inset, min(x1, w - inset))
    y0 = max(inset, min(y0, h - inset))
    y1 = max(inset, min(y1, h - inset))
    return x0, y0, x1, y1


_FILL, _OUTLINE = (255, 214, 0, 70), (240, 150, 0, 255)
_SEL_FILL, _SEL_OUTLINE = (255, 60, 60, 70), (220, 20, 20, 255)


def _png(img: Image.Image) -> bytes:
    buf = io.BytesIO()
    img.save(buf, "PNG")
    return buf.getvalue()


def render_crop(doc_id: str, page_no: int, bbox) -> bytes:
    """PNG bytes of a zoomed, highlighted crop around bbox (PDF points)."""
    x0, top, x1, bottom = bbox
    page = _render_page(doc_id, page_no)
    s = _SCALE
    cx0 = max(0, int((x0 - _PAD_X) * s))
    cy0 = max(0, int((top - _PAD_Y) * s))
    cx1 = min(page.width, int((x1 + _PAD_X) * s))
    cy1 = min(page.height, int((bottom + _PAD_Y) * s))
    if cx1 <= cx0 or cy1 <= cy0:
        raise ValueError("Box is outside the page")
    crop = page.crop((cx0, cy0, cx1, cy1)).convert("RGBA")

    overlay = Image.new("RGBA", crop.size, (0, 0, 0, 0))
    rx0, ry0, rx1, ry1 = _clamp_box(
        x0 * s - cx0 - 2, top * s - cy0 - 2, x1 * s - cx0 + 2, bottom * s - cy0 + 2,
        crop.width, crop.height,
    )
    ImageDraw.Draw(overlay).rectangle([rx0, ry0, rx1, ry1], fill=_FILL, outline=_OUTLINE, width=2)
    return _png(Image.alpha_composite(crop, overlay).convert("RGB"))


def render_page_with_highlights(doc_id: str, page_no: int, boxes: list, selected_label: str | None = None) -> bytes:
    """PNG bytes of a full page with every located field's bbox outlined.

    ``boxes`` is a list of (label, (x0, top, x1, bottom)) in PDF points. The box
    matching ``selected_label`` (if any) is drawn last, in a distinct color and
    thicker border, so the currently-selected field stands out.
    """
    page = _render_page(doc_id, page_no)
    s = _SCALE
    overlay = Image.new("RGBA", page.size, (0, 0, 0, 0))
    draw = ImageDraw.Draw(overlay)
    for label, (x0, top, x1, bottom) in sorted(boxes, key=lambda b: b[0] == selected_label):
        selected = label == selected_label
        width = 3 if selected else 2
        rx0, ry0, rx1, ry1 = _clamp_box(
            x0 * s - width, top * s - width, x1 * s + width, bottom * s + width,
            page.width, page.height, inset=width,
        )
        draw.rectangle(
            [rx0, ry0, rx1, ry1],
            fill=_SEL_FILL if selected else _FILL,
            outline=_SEL_OUTLINE if selected else _OUTLINE,
            width=width,
        )
    return _png(Image.alpha_composite(page.convert("RGBA"), overlay).convert("RGB"))
