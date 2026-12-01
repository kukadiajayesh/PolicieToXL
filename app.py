"""
Local Flask backend for the insurance-policy PDF extractor.

Reuses the offline extraction logic in `extract_policies.py`. Nothing leaves the
machine: PDFs are read locally, parsed with regex, and an Excel file is written
to a local path you choose. Serves the prebuilt React UI from ./frontend/dist.

Run:
    python app.py
Then open http://127.0.0.1:5001 in your browser.
"""

# Deferred annotation evaluation — required so this module still imports under
# Python 3.8 (the Windows build target for Windows 7 support). Without it,
# `X | None` and `list[...]`/`dict[...]`/`tuple[...]` type hints below raise
# TypeError at import time on 3.8 (PEP 604 unions and builtin generic
# subscripting are 3.10+/3.9+ features). Safe on any Python version since
# nothing in this module calls typing.get_type_hints() at runtime.
from __future__ import annotations

import os
import io
import base64
import re
import sys
import glob
import json
import uuid
import queue
import atexit
import shutil
import logging
import tempfile
import threading
import time
import subprocess
import collections
import contextlib
from functools import lru_cache

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
)

# ── In-memory log buffer + SSE fan-out ──────────────────────────────────────
_log_buffer: collections.deque = collections.deque(maxlen=200)
_log_subscribers: list[queue.Queue] = []
_log_lock = threading.Lock()


class _UILogHandler(logging.Handler):
    def emit(self, record):
        line = self.format(record)
        with _log_lock:
            _log_buffer.append(line)
            for q in _log_subscribers:
                try:
                    q.put_nowait(line)
                except queue.Full:
                    pass


_ui_handler = _UILogHandler()
_ui_handler.setFormatter(
    logging.Formatter("%(name)s: %(message)s")
)
logging.getLogger().addHandler(_ui_handler)
logger = logging.getLogger(__name__)
# ────────────────────────────────────────────────────────────────────────────

from flask import Flask, request, jsonify, send_from_directory, send_file, Response, stream_with_context
from werkzeug.utils import safe_join
import pandas as pd

import pypdfium2 as pdfium
from PIL import Image, ImageDraw

from extract_policies import (
    read_document,
    extract_fields_gemini,
    extract_fields_gemini_vision,
    locate_fields,
    _is_text_poor,
    _LLM_FIELDS,
    gemini_status,
    PDFIUM_LOCK,
)

# When frozen by PyInstaller, bundled data lives under sys._MEIPASS. In a normal
# source checkout it lives next to this file.
BASE_DIR = getattr(sys, "_MEIPASS", os.path.dirname(os.path.abspath(__file__)))
DIST_DIR = os.path.join(BASE_DIR, "frontend", "dist")
ASSETS_DIR = os.path.join(BASE_DIR, "assets")

# Column order shown in the UI / written to Excel.
COLUMNS = [
    "Document Type",
    "Party Name",
    "Insurance Company",
    "Policy No.",
    "Reg Number",
    "Vehicle No",
    "Type of Insurance",
    "Premium",
    "Date Start",
    "End Date",
    "Date",
    "Start Date",
    "Expiry Date",
    "NCB (applied this yr)",
    "Source File",
]

# ── PDF preview cache ───────────────────────────────────────────────────────
# To render hover previews we must keep the source PDFs reachable for the life
# of the process. Uploaded files are copied into this temp dir; folder-scanned
# files are referenced in place. A doc_id keeps real paths out of the URL/API.
_DOC_DIR = tempfile.mkdtemp(prefix="pdfxl_docs_")
_DOC_REGISTRY: dict[str, str] = {}
_DOC_LOCK = threading.Lock()
# doc_id → number of renders currently reading it. A pinned doc is never evicted,
# so a registration burst can't delete a PDF out from under an in-flight render.
_DOC_INUSE: collections.Counter[str] = collections.Counter()
# Cap the registry so a long-running session can't accumulate unbounded
# uploaded-PDF copies; evicting the oldest just disables its hover preview.
_MAX_DOCS = 500
# Don't leave copies of uploaded PDFs behind when the app closes.
atexit.register(lambda: shutil.rmtree(_DOC_DIR, ignore_errors=True))

# Preview render settings (PDF points → pixels).
_PREVIEW_SCALE = 3.0   # render resolution
_PREVIEW_PAD_X = 70    # context kept left/right of the value, in points
_PREVIEW_PAD_Y = 26    # context kept above/below the value, in points


def _register_doc(src_path: str, copy: bool) -> str:
    """Register a PDF for later preview and return its doc_id."""
    doc_id = uuid.uuid4().hex
    if copy:
        dst = os.path.join(_DOC_DIR, doc_id + ".pdf")
        shutil.copyfile(src_path, dst)
        path = dst
    else:
        path = os.path.abspath(src_path)
    with _DOC_LOCK:
        _DOC_REGISTRY[doc_id] = path
        while len(_DOC_REGISTRY) > _MAX_DOCS:
            # Evict oldest-first, but skip anything a render is holding: both the
            # pin and this check happen under _DOC_LOCK, so a doc we pass over
            # here cannot start being used before we unlink it.
            old_id = next((d for d in _DOC_REGISTRY if d not in _DOC_INUSE), None)
            if old_id is None:
                # Everything is pinned (bounded by in-flight requests). Stay over
                # cap for now; the next registration trims once renders finish.
                break
            old_path = _DOC_REGISTRY.pop(old_id)
            if old_path.startswith(_DOC_DIR):
                try:
                    os.unlink(old_path)
                except OSError:
                    pass
    return doc_id


@contextlib.contextmanager
def _doc_path(doc_id: str):
    """Resolve doc_id → path, pinning it against eviction for the duration."""
    with _DOC_LOCK:
        path = _DOC_REGISTRY.get(doc_id)
        if not path:
            raise KeyError(doc_id)
        _DOC_INUSE[doc_id] += 1
    try:
        yield path
    finally:
        with _DOC_LOCK:
            _DOC_INUSE[doc_id] -= 1
            if _DOC_INUSE[doc_id] <= 0:
                del _DOC_INUSE[doc_id]


def _clean_policy_no(row: dict) -> None:
    """Drop stray whitespace the OCR/LLM sometimes inserts between digits."""
    val = row.get("Policy No.")
    if isinstance(val, str) and val:
        row["Policy No."] = re.sub(r"\s+", "", val)


def _augment_row(row: dict, pdf_path: str, copy: bool, pages_words=None, locations=None) -> dict:
    """Attach a doc_id and per-field source locations for the hover preview."""
    _clean_policy_no(row)
    doc_id = _register_doc(pdf_path, copy=copy)
    if locations is None:
        try:
            locations = locate_fields(pdf_path, row, pages_words=pages_words)
        except Exception as exc:  # noqa: BLE001 — preview is best-effort
            logger.warning("Field location failed for %s: %s", row.get("Source File"), exc)
            locations = {}
    row["_doc_id"] = doc_id
    row["_locations"] = locations
    return row


# ── API-key storage ──────────────────────────────────────────────────────────
# The env var wins; otherwise a key saved from the UI lives in a plain JSON
# config file in the user's home directory.
_CONFIG_PATH = os.path.join(os.path.expanduser("~"), ".pdfxl_config.json")
_CONFIG_LOCK = threading.Lock()


def _config_read() -> dict:
    try:
        with open(_CONFIG_PATH, encoding="utf-8") as f:
            cfg = json.load(f)
        return cfg if isinstance(cfg, dict) else {}
    except (OSError, ValueError):
        return {}


def _config_write_key(config_key: str, key: str | None) -> None:
    """Set (or drop, when None/empty) one entry in the config file."""
    with _CONFIG_LOCK:
        cfg = _config_read()
        if key:
            cfg[config_key] = key
        else:
            cfg.pop(config_key, None)
        with open(_CONFIG_PATH, "w", encoding="utf-8") as f:
            json.dump(cfg, f, indent=2)


# ── Gemini API key ──────────────────────────────────────────────────────────
def _load_saved_gemini_key() -> str:
    return str(_config_read().get("gemini_api_key") or "")


def _save_gemini_key(key: str) -> None:
    _config_write_key("gemini_api_key", key)


def _gemini_key() -> str:
    return (
        os.environ.get("GEMINI_API_KEY")
        or os.environ.get("GOOGLE_API_KEY")
        or _load_saved_gemini_key()
    )


def _gemini_key_info() -> dict:
    """Describe the configured key for the settings UI (never the key itself)."""
    env_key = os.environ.get("GEMINI_API_KEY") or os.environ.get("GOOGLE_API_KEY")
    key = env_key or _load_saved_gemini_key()
    if not key:
        return {"key_set": False, "masked": "", "source": ""}
    masked = key[:4] + "…" + key[-4:] if len(key) > 12 else "•••"
    return {"key_set": True, "masked": masked, "source": "env" if env_key else "saved"}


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
            page = pdf[page_no]
            if hasattr(page, "render_topil"):
                return page.render_topil(scale=_PREVIEW_SCALE).convert("RGB")
            else:
                return page.render(scale=_PREVIEW_SCALE).to_pil().convert("RGB")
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


def _render_crop(doc_id: str, page_no: int, bbox) -> bytes:
    """Return PNG bytes of a zoomed, highlighted crop around bbox (PDF points)."""
    x0, top, x1, bottom = bbox
    page = _render_page(doc_id, page_no)
    s = _PREVIEW_SCALE
    cx0 = max(0, int((x0 - _PREVIEW_PAD_X) * s))
    cy0 = max(0, int((top - _PREVIEW_PAD_Y) * s))
    cx1 = min(page.width, int((x1 + _PREVIEW_PAD_X) * s))
    cy1 = min(page.height, int((bottom + _PREVIEW_PAD_Y) * s))
    crop = page.crop((cx0, cy0, cx1, cy1)).convert("RGBA")

    overlay = Image.new("RGBA", crop.size, (0, 0, 0, 0))
    draw = ImageDraw.Draw(overlay)
    rx0, ry0, rx1, ry1 = _clamp_box(
        x0 * s - cx0 - 2, top * s - cy0 - 2, x1 * s - cx0 + 2, bottom * s - cy0 + 2,
        crop.width, crop.height,
    )
    draw.rectangle(
        [rx0, ry0, rx1, ry1],
        fill=(255, 214, 0, 70),
        outline=(240, 150, 0, 255),
        width=2,
    )
    out = Image.alpha_composite(crop, overlay).convert("RGB")
    buf = io.BytesIO()
    out.save(buf, "PNG")
    buf.seek(0)
    return buf.getvalue()


def _render_page_with_highlights(doc_id: str, page_no: int, boxes: list, selected_label: str | None = None) -> bytes:
    """Return PNG bytes of a full page with every located field's bbox outlined.

    ``boxes`` is a list of (label, (x0, top, x1, bottom)) in PDF points. The box
    matching ``selected_label`` (if any) is drawn last, in a distinct color and
    thicker border, so the currently-selected field stands out.
    """
    page = _render_page(doc_id, page_no)
    s = _PREVIEW_SCALE
    overlay = Image.new("RGBA", page.size, (0, 0, 0, 0))
    draw = ImageDraw.Draw(overlay)
    ordered = sorted(boxes, key=lambda b: b[0] == selected_label)
    for label, (x0, top, x1, bottom) in ordered:
        is_selected = label == selected_label
        width = 3 if is_selected else 2
        rx0, ry0, rx1, ry1 = _clamp_box(
            x0 * s - width, top * s - width, x1 * s + width, bottom * s + width,
            page.width, page.height, inset=width,
        )
        draw.rectangle(
            [rx0, ry0, rx1, ry1],
            fill=(255, 60, 60, 70) if is_selected else (255, 214, 0, 70),
            outline=(220, 20, 20, 255) if is_selected else (240, 150, 0, 255),
            width=width,
        )
    out = Image.alpha_composite(page.convert("RGBA"), overlay).convert("RGB")
    buf = io.BytesIO()
    out.save(buf, "PNG")
    buf.seek(0)
    return buf.getvalue()
# ────────────────────────────────────────────────────────────────────────────

app = Flask(__name__, static_folder=None)
# Reject pathological uploads before they hit the disk; policy PDFs are small.
app.config["MAX_CONTENT_LENGTH"] = 100 * 1024 * 1024  # 100 MB


@app.errorhandler(413)
def _too_large(e):
    return jsonify({"error": "File too large (limit is 100 MB)."}), 413


# ----------------------------------------------------------------------------
# Static frontend
# ----------------------------------------------------------------------------
@app.route("/app-icon.png")
def serve_icon():
    return send_from_directory(ASSETS_DIR, "icon.png")


@app.route("/")
def index():
    if os.path.exists(os.path.join(DIST_DIR, "index.html")):
        return send_from_directory(DIST_DIR, "index.html")
    return (
        "<h2>Frontend not built yet.</h2>"
        "<p>Run <code>cd frontend &amp;&amp; npm install &amp;&amp; npm run build</code> "
        "then restart this server.</p>",
        200,
    )


@app.route("/<path:path>")
def static_proxy(path):
    # safe_join refuses traversal outside DIST_DIR (returns None).
    full = safe_join(DIST_DIR, path)
    if full and os.path.isfile(full):
        return send_from_directory(DIST_DIR, path)
    # SPA fallback
    return send_from_directory(DIST_DIR, "index.html")


# ----------------------------------------------------------------------------
# API
# ----------------------------------------------------------------------------
@app.route("/api/scan", methods=["POST"])
def scan():
    """List the PDFs found in a local folder path."""
    data = request.get_json(silent=True) or {}
    folder = (data.get("folder") or "").strip()
    folder = os.path.expanduser(folder)
    if not folder or not os.path.isdir(folder):
        return jsonify({"error": f"Not a folder: {folder}"}), 400
    # Case-insensitive: schedules arrive as both "x.pdf" and "x.PDF".
    pdfs = sorted(
        p for p in glob.glob(os.path.join(folder, "*")) if p.lower().endswith(".pdf")
    )
    files = [{"name": os.path.basename(p), "path": p} for p in pdfs]
    return jsonify({"files": files})


def _do_extract(path: str, text: str, model: str) -> dict:
    if not model:
        model = "gemini-2.5-flash"
    key = _gemini_key()
    name = os.path.basename(path)
    # Gemini models are all multimodal, so route on the text layer alone:
    # good text goes as a (cheap, fast) text prompt, a poor/scanned layer
    # sends the PDF itself.
    if not _is_text_poor(text):
        row = extract_fields_gemini(text, model, key)
        if any(row.get(k) for k in _LLM_FIELDS):
            return row
        logger.warning(
            "Gemini text extraction found no fields for %s; retrying with "
            "the PDF itself", name,
        )
    return extract_fields_gemini_vision(path, model, key)


def _extract_one(path, model=""):
    text, pages_words = read_document(path)
    row = _do_extract(path, text, model)
    row["Source File"] = os.path.basename(path)
    return _augment_row(row, path, copy=False, pages_words=pages_words)


@app.route("/api/app-info", methods=["GET"])
def app_info():
    """Runtime info for the frontend (e.g. whether to show the debug logs panel)."""
    return jsonify({"dev": not hasattr(sys, "_MEIPASS")})


@app.route("/api/gemini/status", methods=["GET"])
def api_gemini_status():
    """Return Gemini availability (key configured + valid) and usable models."""
    key = _gemini_key()
    status = gemini_status(key)
    status["key_set"] = bool(key)
    if status.get("ok"):
        models = status.get("models") or []
        # Fallback order for the folder watcher: recommended model first.
        _usable_models[:] = [m["name"] for m in sorted(models, key=lambda m: not m.get("recommended"))]
    return jsonify(status)


@app.route("/api/gemini/usage", methods=["GET"])
def api_gemini_usage():
    """This app's per-model Gemini usage plus limits learned from 429s.

    ?models=a,b limits the response to those models; otherwise every model
    with usage or a known limit today.
    """
    import gemini_usage
    names = [m for m in (request.args.get("models") or "").split(",") if m]
    return jsonify(gemini_usage.snapshot(names) if names else gemini_usage.snapshot_all())


@app.route("/api/gemini/key", methods=["GET", "POST", "DELETE"])
def api_gemini_key():
    """Manage the locally stored Gemini API key (settings UI).

    GET    → masked description of the configured key (never the key itself).
    POST   → validate {"api_key": ...} against Google and save it.
    DELETE → forget the saved key (an env-var key cannot be removed from here).
    """
    if request.method == "GET":
        return jsonify(_gemini_key_info())

    if request.method == "DELETE":
        try:
            _save_gemini_key("")
        except OSError as e:
            return jsonify({"ok": False, "error": f"Could not update config: {e}"}), 500
        return jsonify({"ok": True, **_gemini_key_info()})

    data = request.get_json(silent=True) or {}
    key = (data.get("api_key") or "").strip()
    # Copy/paste can smuggle in invisible unicode (non-breaking spaces, smart
    # quotes, zero-width chars); real Gemini keys are plain ASCII.
    key = key.encode("ascii", "ignore").decode("ascii").strip()
    if not key:
        return jsonify({"ok": False, "error": "Empty API key"}), 400
    status = gemini_status(key)  # listing models doubles as key validation
    if not status.get("ok"):
        status.update(_gemini_key_info())
        return jsonify(status), 400
    try:
        _save_gemini_key(key)
    except OSError as e:
        return jsonify({"ok": False, "error": f"Could not save key: {e}"}), 500
    status.update(_gemini_key_info())
    return jsonify(status)


@app.route("/api/extract", methods=["POST"])
def extract():
    """
    Extract fields from one PDF.

    Accepts either a multipart upload (field name "file") for drag-and-dropped
    files, or JSON {"path": "/abs/path.pdf"} for files already on disk.
    Optional fields: "model" (model name).
    """
    # multipart upload (drag & drop)
    if "file" in request.files:
        f = request.files["file"]
        name = f.filename or "uploaded.pdf"
        model = request.form.get("model", "")
        with tempfile.NamedTemporaryFile(suffix=".pdf", delete=False) as tmp:
            # Save through the open handle (re-opening by name breaks on Windows).
            f.save(tmp)
            tmp_path = tmp.name
        try:
            text, pages_words = read_document(tmp_path)
            row = _do_extract(tmp_path, text, model)
            row["Source File"] = name
            # copy=True keeps a copy alive for previews after the temp is removed
            return jsonify({"row": _augment_row(row, tmp_path, copy=True, pages_words=pages_words)})
        except Exception as e:  # noqa: BLE001
            return jsonify({"error": str(e), "source": name}), 500
        finally:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass

    # path on disk (folder scan)
    data = request.get_json(silent=True) or {}
    path = (data.get("path") or "").strip()
    model = data.get("model", "")
    if not path or not os.path.isfile(path):
        return jsonify({"error": f"Not a file: {path}"}), 400
    try:
        return jsonify({"row": _extract_one(path, model)})
    except Exception as e:  # noqa: BLE001
        return jsonify({"error": str(e), "source": os.path.basename(path)}), 500


@app.route("/api/preview", methods=["GET"])
def preview():
    """Render a zoomed, highlighted crop of the source PDF for one field.

    Query params: doc_id, page, x0, top, x1, bottom (the located bounding box).
    Returns a PNG so the UI can show it in a hover popover for verification.
    """
    doc_id = request.args.get("doc_id", "")
    with _DOC_LOCK:
        path = _DOC_REGISTRY.get(doc_id)
    if not path or not os.path.isfile(path):
        return jsonify({"error": "Unknown document."}), 404
    try:
        page_no = int(request.args.get("page", "0"))
        bbox = (
            float(request.args["x0"]),
            float(request.args["top"]),
            float(request.args["x1"]),
            float(request.args["bottom"]),
        )
    except (KeyError, ValueError):
        return jsonify({"error": "Bad preview parameters."}), 400
    if page_no < 0 or bbox[2] <= bbox[0] or bbox[3] <= bbox[1]:
        return jsonify({"error": "Bad preview parameters."}), 400
    try:
        png = _render_crop(doc_id, page_no, bbox)
    except Exception as e:  # noqa: BLE001
        return jsonify({"error": str(e)}), 500
    return send_file(io.BytesIO(png), mimetype="image/png")


@app.route("/api/render-page", methods=["GET"])
def render_page():
    """Render a full PDF page with every located field's bbox highlighted.

    Query params: doc_id, page, locations (JSON: {field: {page, bbox}}).
    Only boxes whose page matches the requested page are drawn. Returns a PNG.
    """
    doc_id = request.args.get("doc_id", "")
    with _DOC_LOCK:
        path = _DOC_REGISTRY.get(doc_id)
    if not path or not os.path.isfile(path):
        return jsonify({"error": "Unknown document."}), 404
    try:
        page_no = int(request.args.get("page", "0"))
    except ValueError:
        return jsonify({"error": "Bad page number."}), 400
    if page_no < 0:
        return jsonify({"error": "Bad page number."}), 400
    try:
        locations = json.loads(request.args.get("locations", "{}"))
    except ValueError:
        locations = {}
    boxes = []
    for label, loc in (locations or {}).items():
        try:
            if int(loc.get("page", -1)) != page_no:
                continue
            bbox = loc["bbox"]
            box = (float(bbox[0]), float(bbox[1]), float(bbox[2]), float(bbox[3]))
        except (KeyError, TypeError, ValueError, IndexError):
            continue
        boxes.append((label, box))
    selected = request.args.get("selected") or None
    try:
        png = _render_page_with_highlights(doc_id, page_no, boxes, selected_label=selected)
    except Exception as e:  # noqa: BLE001
        return jsonify({"error": str(e)}), 500
    return send_file(io.BytesIO(png), mimetype="image/png")


@app.route("/api/open-pdf", methods=["GET"])
def open_pdf():
    """Serve the full PDF file for viewing/downloading.

    Query param: doc_id
    Returns the PDF file so the browser can display or download it.
    """
    doc_id = request.args.get("doc_id", "")
    with _DOC_LOCK:
        path = _DOC_REGISTRY.get(doc_id)
    if not path or not os.path.isfile(path):
        return jsonify({"error": "Unknown document."}), 404
    try:
        # Get the filename for the download/save-as suggestion
        filename = os.path.basename(path)
        return send_file(
            path,
            mimetype="application/pdf",
            as_attachment=False,  # Display inline in browser if possible
            download_name=filename
        )
    except Exception as e:  # noqa: BLE001
        return jsonify({"error": str(e)}), 500


@app.route("/api/export", methods=["POST"])
def export():
    """
    Write the (possibly edited) rows to an Excel file.

    If `output_path` is given, save there and return the path. Otherwise stream
    the .xlsx back to the browser as a download.
    """
    data = request.get_json(silent=True) or {}
    rows = data.get("rows") or []
    output_path = (data.get("output_path") or "").strip()
    if not rows or not all(isinstance(r, dict) for r in rows):
        return jsonify({"error": "No rows to export."}), 400

    cols = [c for c in COLUMNS if any(c in r for r in rows)] or COLUMNS
    df = pd.DataFrame(rows)
    df = df.reindex(columns=cols)

    if output_path:
        output_path = os.path.expanduser(output_path)
        if not output_path.lower().endswith(".xlsx"):
            output_path += ".xlsx"
        try:
            os.makedirs(os.path.dirname(os.path.abspath(output_path)), exist_ok=True)
            df.to_excel(output_path, index=False)
        except Exception as e:  # noqa: BLE001 — surface disk/permission errors as JSON
            return jsonify({"error": f"Could not save {output_path}: {e}"}), 500
        return jsonify({"saved": output_path, "rows": len(df)})

    buf = io.BytesIO()
    try:
        df.to_excel(buf, index=False)
    except Exception as e:  # noqa: BLE001
        return jsonify({"error": f"Could not build Excel file: {e}"}), 500
    buf.seek(0)
    return send_file(
        buf,
        as_attachment=True,
        download_name="policies.xlsx",
        mimetype="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    )


@app.route("/api/logs")
def stream_logs():
    """SSE endpoint — streams log lines to the UI."""
    def generate():
        with _log_lock:
            buffered = list(_log_buffer)
            q: queue.Queue = queue.Queue(maxsize=200)
            _log_subscribers.append(q)
        def _sse(line: str) -> str:
            # Multi-line messages must use repeated "data:" prefixes per SSE spec.
            return "data: " + line.replace("\n", "\ndata: ") + "\n\n"

        try:
            for line in buffered:
                yield _sse(line)
            while True:
                try:
                    line = q.get(timeout=30)
                    yield _sse(line)
                except queue.Empty:
                    yield ": keepalive\n\n"
        finally:
            with _log_lock:
                try:
                    _log_subscribers.remove(q)
                except ValueError:
                    pass

    return Response(
        stream_with_context(generate()),
        mimetype="text/event-stream",
        headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
    )


@app.route("/api/shutdown", methods=["POST"])
def shutdown():
    """Stop the server process.

    Closing the browser tab deliberately leaves the server running (the folder
    watcher keeps working in the background). The production build has no
    console window, so POSTing here is the clean way to stop it.
    """
    threading.Thread(target=_stop_server, args=(0.3,), daemon=True).start()
    return jsonify({"ok": True})


def _stop_server(delay: float = 0.0) -> None:
    time.sleep(delay)  # let a pending response reach the browser first
    shutil.rmtree(_DOC_DIR, ignore_errors=True)  # atexit won't run under os._exit
    os._exit(0)


# ── Auto-extract from a watched folder ──────────────────────────────────────
from folder_watch import FolderWatcher, default_excel_path  # noqa: E402

_usable_models: list[str] = []  # filled by /api/gemini/status
_watcher = FolderWatcher(
    extract_fn=lambda path, model: _extract_one(path, model),
    models_fn=lambda: list(_usable_models),
    config_read=_config_read,
    config_write=_config_write_key,
    notify_fn=lambda title, message: __import__("tray").notify(title, message),
)


def _system_env() -> dict:
    """Environment for launching OS tools (dialogs, file openers).

    A PyInstaller build on Linux points LD_LIBRARY_PATH at its bundled libs,
    which breaks system binaries like zenity/xdg-open; restore the original.
    """
    env = dict(os.environ)
    if getattr(sys, "frozen", False) and sys.platform.startswith("linux"):
        orig = env.get("LD_LIBRARY_PATH_ORIG")
        if orig is not None:
            env["LD_LIBRARY_PATH"] = orig
        else:
            env.pop("LD_LIBRARY_PATH", None)
    return env


def _native_pick(kind: str, default_dir: str = "") -> str | None:
    """Show the OS's folder / save-file dialog. Returns a path, or None if cancelled.

    macOS: AppleScript. Windows: WinForms via PowerShell (5.1 ships with every
    supported Windows; 2.0 on Windows 7 works too). Linux: zenity, then
    kdialog. When none is available, the UI's text field is the way in.
    """
    default_dir = default_dir if default_dir and os.path.isdir(default_dir) else os.path.expanduser("~")
    default_name = "Extracted Policies.xlsx"
    run = dict(capture_output=True, timeout=900, env=_system_env())

    if sys.platform == "darwin":
        q = lambda v: v.replace("\\", "\\\\").replace('"', '\\"')  # AppleScript string escape
        if kind == "folder":
            script = (
                'return POSIX path of (choose folder with prompt "Choose the folder to watch for PDFs:" '
                f'default location POSIX file "{q(default_dir)}")'
            )
        else:
            script = (
                'return POSIX path of (choose file name with prompt "Save extracted data to:" '
                f'default name "{default_name}" default location POSIX file "{q(default_dir)}")'
            )
        r = subprocess.run(["osascript", "-e", script], text=True, **run)
        out = (r.stdout or "").strip()
        return out if r.returncode == 0 and out else None

    if sys.platform == "win32":
        q = lambda v: v.replace("'", "''")  # PowerShell single-quoted string escape
        # The dialog is opened by a background process, so Windows' foreground
        # lock can leave it hidden behind the browser (or never activated). Show a
        # transparent 1x1 TopMost owner at screen centre (the dialog centres on its
        # owner, so it must be on-screen), tap Alt (which lifts the foreground
        # lock), then activate the owner so the dialog opens in front with focus.
        owner = (
            "Add-Type -AssemblyName System.Drawing;"
            "Add-Type -Name U -Namespace W -MemberDefinition '"
            "[DllImport(\"user32.dll\")] public static extern void keybd_event(byte k, byte s, uint f, UIntPtr e);"
            "[DllImport(\"user32.dll\")] public static extern bool SetForegroundWindow(IntPtr h);';"
            "$o=New-Object System.Windows.Forms.Form;$o.TopMost=$true;$o.ShowInTaskbar=$false;"
            "$o.FormBorderStyle='None';$o.Opacity=0;$o.StartPosition='CenterScreen';"
            "$o.Size=New-Object System.Drawing.Size(1,1);$o.Show();"
            "[W.U]::keybd_event(0x12,0,0,[UIntPtr]::Zero);[W.U]::keybd_event(0x12,0,2,[UIntPtr]::Zero);"
            "[void][W.U]::SetForegroundWindow($o.Handle);$o.Activate();"
        )
        if kind == "folder":
            body = (
                "$d=New-Object System.Windows.Forms.FolderBrowserDialog;"
                "$d.Description='Choose the folder to watch for PDFs';"
                f"$d.SelectedPath='{q(default_dir)}';"
                "if($d.ShowDialog($o) -eq 'OK'){[Console]::Out.Write($d.SelectedPath)}"
            )
        else:
            body = (
                "$d=New-Object System.Windows.Forms.SaveFileDialog;"
                "$d.Filter='Excel workbook (*.xlsx)|*.xlsx';"
                f"$d.FileName='{default_name}';$d.InitialDirectory='{q(default_dir)}';"
                "if($d.ShowDialog($o) -eq 'OK'){[Console]::Out.Write($d.FileName)}"
            )
        ps = (
            "[Console]::OutputEncoding=[Text.Encoding]::UTF8;"  # non-ASCII folder names
            "Add-Type -AssemblyName System.Windows.Forms;" + owner + body
        )
        r = subprocess.run(
            # -EncodedCommand (UTF-16LE base64) sidesteps Windows command-line quote mangling.
            ["powershell", "-NoProfile", "-NonInteractive", "-STA", "-ExecutionPolicy", "Bypass",
             "-EncodedCommand", base64.b64encode(ps.encode("utf-16-le")).decode("ascii")],
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0), **run,
        )
        out = (r.stdout or b"").decode("utf-8", "replace").strip().lstrip("\ufeff")
        return out or None

    # Linux / other Unix
    start = os.path.join(default_dir, "") if kind == "folder" else os.path.join(default_dir, default_name)
    candidates = [
        ["zenity", "--file-selection", "--directory", f"--filename={start}"] if kind == "folder" else
        ["zenity", "--file-selection", "--save", "--confirm-overwrite", f"--filename={start}"],
        ["kdialog", "--getexistingdirectory", default_dir] if kind == "folder" else
        ["kdialog", "--getsavefilename", start, "*.xlsx"],
    ]
    for args in candidates:
        try:
            r = subprocess.run(args, text=True, **run)
        except FileNotFoundError:
            continue
        out = (r.stdout or "").strip()
        return out if r.returncode == 0 and out else None
    raise RuntimeError("No folder picker found (install zenity or kdialog) — type the path instead.")


def _open_with_os(target: str) -> None:
    if sys.platform == "darwin":
        subprocess.Popen(["open", target])
    elif sys.platform == "win32":
        os.startfile(target)  # noqa: S606
    else:
        subprocess.Popen(["xdg-open", target], env=_system_env())


@app.route("/api/watch", methods=["GET", "POST"])
def api_watch():
    """GET: watcher status. POST {folder?, excel?, enabled?, model?, column_order?}: update."""
    if request.method == "GET":
        return jsonify(_watcher.status())
    data = request.get_json(silent=True) or {}
    changes = {k: data[k] for k in ("folder", "excel", "enabled", "model", "column_order") if k in data}
    if "folder" in changes:
        folder = os.path.expanduser(str(changes["folder"] or "").strip())
        if folder and not os.path.isdir(folder):
            return jsonify({"error": f"Not a folder: {folder}"}), 400
        changes["folder"] = folder
    if "excel" in changes:
        excel = os.path.expanduser(str(changes["excel"] or "").strip())
        if excel and not excel.lower().endswith(".xlsx"):
            excel += ".xlsx"
        changes["excel"] = excel
    if changes.get("enabled") and not (changes.get("folder") or _watcher.settings()["folder"]):
        return jsonify({"error": "Choose a folder first."}), 400
    return jsonify(_watcher.configure(**changes))


@app.route("/api/watch/retry", methods=["POST"])
def api_watch_retry():
    _watcher.retry_failed()
    return jsonify(_watcher.status())


@app.route("/api/watch/pick", methods=["POST"])
def api_watch_pick():
    """Native picker for the watch folder ("folder") or the workbook ("excel")."""
    kind = (request.get_json(silent=True) or {}).get("kind")
    s = _watcher.settings()
    # One dialog at a time — repeated clicks would otherwise stack hidden dialogs.
    if not _pick_lock.acquire(blocking=False):
        return jsonify({"error": "A picker window is already open — finish or cancel it first."}), 409
    try:
        path = _native_pick("folder" if kind == "folder" else "excel", s["folder"])
    except Exception as e:  # noqa: BLE001
        return jsonify({"error": str(e)}), 500
    finally:
        _pick_lock.release()
    return jsonify({"path": path} if path else {"cancelled": True})


_pick_lock = threading.Lock()


@app.route("/api/watch/open", methods=["POST"])
def api_watch_open():
    """Open the workbook (or the folder) in the OS's default app."""
    what = (request.get_json(silent=True) or {}).get("what")
    s = _watcher.settings()
    target = os.path.expanduser(s["folder"] if what == "folder" else s["excel"])
    if not target or not os.path.exists(target):
        return jsonify({"error": "Nothing there yet — it's created when the first PDF is extracted."}), 404
    try:
        _open_with_os(target)
    except Exception as e:  # noqa: BLE001
        return jsonify({"error": f"Could not open it: {e}"}), 500
    return jsonify({"ok": True})


@app.route("/api/pick_output", methods=["POST"])
def pick_output():
    """Open a native save-file dialog and return the chosen path."""
    script = (
        'tell application "Finder"\n'
        '  set f to choose file name with prompt "Save Excel file as:" '
        'default name "policies.xlsx"\n'
        '  return POSIX path of f\n'
        'end tell'
    )
    try:
        result = subprocess.run(
            ["osascript", "-e", script],
            capture_output=True, text=True, timeout=120
        )
        if result.returncode == 0:
            return jsonify({"path": result.stdout.strip()})
        return jsonify({"cancelled": True})
    except Exception as e:  # noqa: BLE001
        return jsonify({"error": str(e)}), 500


def _port_open(host: str, port: int, timeout: float = 0.5) -> bool:
    """True if something is already listening on host:port."""
    import socket
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.settimeout(timeout)
        return s.connect_ex((host, port)) == 0


def _open_browser_when_ready(url: str, host: str, port: int, timeout: float = 15.0) -> None:
    """Poll until the server is accepting connections, then open the browser.

    Runs in a background thread started before app.run() blocks the main
    thread, so the browser opens itself instead of requiring a manual visit.
    """
    import webbrowser
    deadline = time.time() + timeout
    while time.time() < deadline:
        if _port_open(host, port, timeout=0.3):
            webbrowser.open(url)
            return
        time.sleep(0.2)


def _serve(host: str, port: int) -> None:
    try:
        app.run(host=host, port=port, threaded=True, debug=False, use_reloader=False)
    except OSError as e:
        print(f"Could not start on {host}:{port} ({e}). Is the app already running?")
        os._exit(1)


if __name__ == "__main__":
    import signal
    import webbrowser
    import tray

    host, port = "127.0.0.1", 5001
    url = f"http://{host}:{port}"

    if _port_open(host, port):
        # Already running (e.g. a previous launch) — just focus a browser tab.
        print(f"{url} is already running — opening browser.")
        webbrowser.open(url)
        sys.exit(0)

    _watcher.start()  # resumes watching if it was on last time
    print(f"Insurance PDF extractor running at {url}")
    print("Opening in your default browser. (Ctrl+C here, or Quit in the tray menu, to stop)")
    threading.Thread(
        target=_open_browser_when_ready, args=(url, host, port), daemon=True
    ).start()

    # The tray icon needs the main thread (AppKit on macOS), so Flask serves
    # from a background thread. Ctrl+C must still stop the app even while a
    # native run loop owns the main thread, hence the default SIGINT action.
    server = threading.Thread(target=_serve, args=(host, port), name="http", daemon=True)
    server.start()
    signal.signal(signal.SIGINT, signal.SIG_DFL)
    shown = tray.run_tray(
        url, _watcher, os.path.join(ASSETS_DIR, "icon.png"),
        on_quit=_stop_server, open_with_os=_open_with_os,
    )
    if not shown:
        server.join()  # no tray on this desktop — run until killed
