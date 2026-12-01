"""
Local Flask backend for the insurance-policy PDF extractor.

PDFs are read locally; their text (or, for scanned files, the PDF itself) is
sent to Google's Gemini API for field extraction. Serves the prebuilt React UI
from ./frontend/dist.

Module map:
    extract_policies.py  PDF reading + Gemini extraction (also a CLI)
    doc_preview.py       source-PDF registry and highlighted page renders
    folder_watch.py      background auto-extract from a watched folder
    config_store.py      ~/.pdfxl_config.json (API key, watch settings)
    gemini_usage.py      per-model request counts and learned rate limits
    native.py            OS dialogs / "open with default app"
    tray.py              menu-bar / system-tray icon and notifications

Run:
    python app.py
Then open http://127.0.0.1:5001 in your browser.
"""

# Deferred annotation evaluation — required so this module still imports under
# Python 3.8 (the Windows build target for Windows 7 support): `X | None` and
# `list[...]` hints raise TypeError at import time on 3.8 without it.
from __future__ import annotations

import collections
import json
import logging
import os
import queue
import re
import sys
import threading
import time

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
_ui_handler.setFormatter(logging.Formatter("%(name)s: %(message)s"))
logging.getLogger().addHandler(_ui_handler)
logger = logging.getLogger(__name__)
# ────────────────────────────────────────────────────────────────────────────

import hashlib  # noqa: E402
import io  # noqa: E402
from urllib.parse import urlsplit  # noqa: E402

from flask import Flask, Response, jsonify, request, send_file, send_from_directory, stream_with_context  # noqa: E402
from werkzeug.security import check_password_hash, generate_password_hash  # noqa: E402
from werkzeug.utils import safe_join  # noqa: E402

import config_store  # noqa: E402
import doc_preview  # noqa: E402
import gemini_usage  # noqa: E402
import native  # noqa: E402
import tray  # noqa: E402
from extract_policies import extract_fields, gemini_status, is_retryable, locate_fields, read_document  # noqa: E402
from folder_watch import FolderWatcher  # noqa: E402

# When frozen by PyInstaller, bundled data lives under sys._MEIPASS. In a normal
# source checkout it lives next to this file.
BASE_DIR = getattr(sys, "_MEIPASS", os.path.dirname(os.path.abspath(__file__)))
DIST_DIR = os.path.join(BASE_DIR, "frontend", "dist")
ASSETS_DIR = os.path.join(BASE_DIR, "assets")


# ── Extraction ──────────────────────────────────────────────────────────────
def _extract_row(path: str, text: str, model: str) -> dict:
    row = extract_fields(path, text, model, config_store.gemini_key())
    # Drop stray whitespace the OCR/LLM sometimes inserts between digits.
    if row.get("Policy No."):
        row["Policy No."] = re.sub(r"\s+", "", row["Policy No."])
    return row


def _watch_extract(path: str, model: str) -> dict:
    """Extraction for the folder watcher: no word boxes, no preview registration
    (nothing displays them, and registering would evict the UI's own previews)."""
    text, _ = read_document(path, want_words=False)
    row = _extract_row(path, text, model)
    row["Source File"] = os.path.basename(path)
    return row


def _attach_preview(row: dict, path: str, pages_words, doc_id: str) -> dict:
    """Attach a doc_id and per-field source locations for the hover preview."""
    try:
        locations = locate_fields(path, row, pages_words=pages_words)
    except Exception as exc:  # noqa: BLE001 — preview is best-effort
        logger.warning("Field location failed for %s: %s", row.get("Source File"), exc)
        locations = {}
    row["_doc_id"] = doc_preview.register(path, doc_id)
    row["_locations"] = locations
    return row


# ── Gemini model list ───────────────────────────────────────────────────────
# Building the list probes every model with a real (1-token) request, which
# counts against the free tier's tiny per-day quotas — so cache a good result
# instead of re-probing on every page load.
_STATUS_TTL = 300
_status_cache: dict = {"key": None, "at": 0.0, "data": None}
_status_lock = threading.Lock()
_usable_models: list[str] = []  # fallback order for the folder watcher, best first


def _remember_status(key: str, status: dict) -> None:
    global _usable_models
    with _status_lock:
        if status.get("ok"):
            _status_cache.update(key=key, at=time.time(), data=dict(status))
            models = status.get("models") or []
            _usable_models = [m["name"] for m in sorted(models, key=lambda m: not m.get("recommended"))]
        else:
            _status_cache.update(key=None, at=0.0, data=None)


def _cached_status(key: str) -> dict | None:
    with _status_lock:
        c = _status_cache
        if c["data"] and c["key"] == key and time.time() - c["at"] < _STATUS_TTL:
            return dict(c["data"])
    return None


# ── Flask app ───────────────────────────────────────────────────────────────
app = Flask(__name__, static_folder=None)
# Reject pathological uploads before they hit the disk; policy PDFs are small.
app.config["MAX_CONTENT_LENGTH"] = 100 * 1024 * 1024  # 100 MB


@app.errorhandler(413)
def _too_large(e):
    return jsonify({"error": "File too large (limit is 100 MB)."}), 413


# ── Remote access (e.g. through ngrok) ──────────────────────────────────────
# Requests made on this computer need no password. Anything else — a tunnel
# like ngrok (which forwards to 127.0.0.1 but keeps its own Host header and adds
# X-Forwarded-For), a LAN client, or a DNS-rebinding page — must send the
# remote-access password via HTTP Basic auth (the browser prompts for it).
# With no password set, remote access is refused outright.
_LOCAL_HOSTS = {"127.0.0.1", "localhost", "::1"}
# Endpoints that act on the host's desktop or on remote access itself.
_HOST_ONLY_PATHS = {"/api/watch/pick", "/api/watch/open", "/api/shutdown", "/api/remote-password"}
_PW_KEY = "remote_password_hash"
_MAX_FAILURES, _FAILURE_WINDOW = 10, 15 * 60
_failures: dict[str, collections.deque] = collections.defaultdict(collections.deque)
_verified: set[str] = set()  # digests of (hash, password) pairs already checked
_auth_lock = threading.Lock()


def _is_remote() -> bool:
    if request.headers.get("X-Forwarded-For") or request.headers.get("X-Forwarded-Host"):
        return True
    if request.remote_addr not in ("127.0.0.1", "::1"):
        return True
    host = urlsplit("//" + (request.host or "")).hostname or ""
    return host.lower() not in _LOCAL_HOSTS


def _client_ip() -> str:
    return (request.headers.get("X-Forwarded-For") or "").split(",")[0].strip() or request.remote_addr or "?"


def _password_ok(pw_hash: str, password: str) -> bool:
    # pbkdf2 is deliberately slow (~0.3 s) and the UI makes a request every few
    # seconds, so remember pairs that already verified.
    digest = hashlib.sha256(f"{pw_hash}\0{password}".encode("utf-8")).hexdigest()
    with _auth_lock:
        if digest in _verified:
            return True
    if not check_password_hash(pw_hash, password):
        return False
    with _auth_lock:
        _verified.add(digest)
    return True


def _recent_failures(ip: str, add: bool = False) -> int:
    now = time.time()
    with _auth_lock:
        q = _failures[ip]
        while q and now - q[0] > _FAILURE_WINDOW:
            q.popleft()
        if add:
            q.append(now)
        n = len(q)
        if not q:
            del _failures[ip]
        return n


@app.before_request
def _guard_remote():
    if not _is_remote():
        return None
    pw_hash = config_store.read().get(_PW_KEY)
    if not pw_hash:
        return Response(
            "Remote access is turned off. Set a remote-access password in Settings "
            "on the computer running the app.\n", 403, mimetype="text/plain",
        )
    ip = _client_ip()
    if _recent_failures(ip) >= _MAX_FAILURES:
        return Response("Too many wrong passwords — try again in 15 minutes.\n", 429, mimetype="text/plain")
    auth = request.authorization
    if not auth or not _password_ok(pw_hash, auth.password or ""):
        if auth:
            _recent_failures(ip, add=True)
            logger.warning("Wrong remote-access password from %s", ip)
        return Response(
            "Password required.\n", 401, mimetype="text/plain",
            headers={"WWW-Authenticate": 'Basic realm="Insurance Policy Extractor", charset="UTF-8"'},
        )
    if request.path in _HOST_ONLY_PATHS:
        return jsonify({"error": "Only available on the computer running the app."}), 403
    return None


# A password generated on first launch is also kept in plain text (in the same
# owner-only file as the Gemini key) so Settings can show it until replaced.
_PW_GENERATED_KEY = "remote_password_generated"
_PW_OFF_KEY = "remote_access_off"  # user chose "Turn off": don't generate a new one


def _set_remote_password(password: str | None, generated: bool = False) -> None:
    """Save (or with None, remove) the remote-access password."""
    config_store.write_key(_PW_KEY, generate_password_hash(password, method="pbkdf2:sha256") if password else None)
    config_store.write_key(_PW_GENERATED_KEY, password if generated else None)
    config_store.write_key(_PW_OFF_KEY, None if password else True)
    with _auth_lock:
        _verified.clear()


def _ensure_remote_password() -> None:
    """First launch: create a random remote-access password so a tunnel is never
    left open (or unusable) by default."""
    import secrets
    cfg = config_store.read()
    if cfg.get(_PW_KEY) or cfg.get(_PW_OFF_KEY):
        return
    alphabet = "abcdefghjkmnpqrstuvwxyz23456789"  # no look-alikes (l/1, o/0, i)
    password = "-".join("".join(secrets.choice(alphabet) for _ in range(4)) for _ in range(3))
    _set_remote_password(password, generated=True)
    # print, not logger: log lines are streamed to the UI's log panel.
    print(f"Remote-access password (for ngrok): {password}  — also shown in Settings.")


@app.route("/api/remote-password", methods=["GET", "POST", "DELETE"])
def api_remote_password():
    """Host-only: GET {set, generated}, POST {"password"} to set/change, DELETE to turn remote access off."""
    if request.method == "GET":
        cfg = config_store.read()
        return jsonify({"set": bool(cfg.get(_PW_KEY)), "generated": cfg.get(_PW_GENERATED_KEY) or None})
    password = None
    if request.method == "POST":
        password = str((request.get_json(silent=True) or {}).get("password") or "")
        if len(password) < 8:
            return jsonify({"error": "Use at least 8 characters."}), 400
    try:
        # Saving the pre-filled generated password keeps it shown in Settings.
        _set_remote_password(password, generated=bool(password) and password == config_store.read().get(_PW_GENERATED_KEY))
    except OSError as e:
        return jsonify({"error": f"Could not save: {e}"}), 500
    return jsonify({"set": password is not None, "generated": None})


# Static frontend -------------------------------------------------------------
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
    if path.startswith("api/"):
        # Unknown API route: a JSON 404, not the SPA's HTML.
        return jsonify({"error": f"Unknown endpoint /{path}"}), 404
    # safe_join refuses traversal outside DIST_DIR (returns None).
    full = safe_join(DIST_DIR, path)
    if full and os.path.isfile(full):
        return send_from_directory(DIST_DIR, path)
    return index()  # SPA fallback


# Gemini ----------------------------------------------------------------------
@app.route("/api/app-info", methods=["GET"])
def app_info():
    """Runtime info for the frontend (e.g. whether to show the debug logs panel)."""
    return jsonify({"dev": not hasattr(sys, "_MEIPASS"), "remote": _is_remote()})


@app.route("/api/gemini/status", methods=["GET"])
def api_gemini_status():
    """Gemini availability (key configured + valid) and usable models.

    Cached for a few minutes; ?refresh=1 forces a fresh probe.
    """
    key = config_store.gemini_key()
    status = None if request.args.get("refresh") else _cached_status(key)
    if status is None:
        status = gemini_status(key)
        _remember_status(key, status)
    status["key_set"] = bool(key)
    return jsonify(status)


@app.route("/api/gemini/usage", methods=["GET"])
def api_gemini_usage():
    """This app's per-model Gemini usage plus limits learned from 429s.

    ?models=a,b limits the response to those models; otherwise every model
    with usage or a known limit today.
    """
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
        return jsonify(config_store.gemini_key_info())

    if request.method == "DELETE":
        try:
            config_store.save_gemini_key("")
        except OSError as e:
            return jsonify({"ok": False, "error": f"Could not update config: {e}"}), 500
        _remember_status("", {"ok": False})  # drop the cached model list
        return jsonify({"ok": True, **config_store.gemini_key_info()})

    data = request.get_json(silent=True) or {}
    # Copy/paste can smuggle in invisible unicode (non-breaking spaces, smart
    # quotes, zero-width chars); real Gemini keys are plain ASCII.
    key = str(data.get("api_key") or "").encode("ascii", "ignore").decode("ascii").strip()
    if not key:
        return jsonify({"ok": False, "error": "Empty API key"}), 400
    status = gemini_status(key)  # listing models doubles as key validation
    if not status.get("ok"):
        status.update(config_store.gemini_key_info())
        return jsonify(status), 400
    try:
        config_store.save_gemini_key(key)
    except OSError as e:
        return jsonify({"ok": False, "error": f"Could not save key: {e}"}), 500
    # An env-var key still wins over the saved one; only cache what's in effect.
    if config_store.gemini_key() == key:
        _remember_status(key, status)
    status.update(config_store.gemini_key_info())
    return jsonify(status)


# Extraction + preview ----------------------------------------------------------
@app.route("/api/extract", methods=["POST"])
def extract():
    """Extract fields from one uploaded PDF (multipart field "file", optional "model").

    On failure the JSON carries "retryable": true when another model may
    succeed (rate limit, overloaded or unknown model), so the UI can fall back.
    """
    f = request.files.get("file")
    if f is None:
        return jsonify({"error": "No file uploaded."}), 400
    name = f.filename or "uploaded.pdf"
    model = request.form.get("model", "")
    # Saved straight into the preview store: the same file serves extraction
    # now and the hover previews later, with no extra copy.
    doc_id, path = doc_preview.new_upload_path()
    try:
        f.save(path)
        text, pages_words = read_document(path)
        row = _extract_row(path, text, model)
    except Exception as e:  # noqa: BLE001 — surface every failure to the UI
        try:
            os.unlink(path)
        except OSError:
            pass
        logger.warning("Extraction failed for %s (%s): %s", name, model or "default model", e)
        return jsonify({"error": str(e), "source": name, "retryable": is_retryable(e)}), 500
    row["Source File"] = name
    return jsonify({"row": _attach_preview(row, path, pages_words, doc_id)})


def _render_response(render, *args):
    try:
        png = render(*args)
    except KeyError:
        return jsonify({"error": "Unknown document."}), 404
    except (IndexError, ValueError) as e:
        return jsonify({"error": str(e)}), 400
    except Exception as e:  # noqa: BLE001
        logger.warning("Preview render failed: %s", e)
        return jsonify({"error": str(e)}), 500
    return send_file(io.BytesIO(png), mimetype="image/png")


@app.route("/api/preview", methods=["GET"])
def preview():
    """Zoomed, highlighted crop of the source PDF around one field (PNG).

    Query params: doc_id, page, x0, top, x1, bottom (the located bounding box).
    """
    try:
        page_no = int(request.args.get("page", "0"))
        bbox = tuple(float(request.args[k]) for k in ("x0", "top", "x1", "bottom"))
    except (KeyError, ValueError):
        return jsonify({"error": "Bad preview parameters."}), 400
    if page_no < 0 or bbox[2] <= bbox[0] or bbox[3] <= bbox[1]:
        return jsonify({"error": "Bad preview parameters."}), 400
    return _render_response(doc_preview.render_crop, request.args.get("doc_id", ""), page_no, bbox)


@app.route("/api/render-page", methods=["GET"])
def render_page():
    """Full PDF page with every located field's bbox highlighted (PNG).

    Query params: doc_id, page, locations (JSON: {field: {page, bbox}}), selected.
    Only boxes on the requested page are drawn.
    """
    try:
        page_no = int(request.args.get("page", "0"))
    except ValueError:
        page_no = -1
    if page_no < 0:
        return jsonify({"error": "Bad page number."}), 400
    try:
        locations = json.loads(request.args.get("locations") or "{}")
    except ValueError:
        locations = {}
    boxes = []
    for label, loc in (locations.items() if isinstance(locations, dict) else ()):
        try:
            if int(loc.get("page", -1)) != page_no:
                continue
            box = tuple(float(v) for v in loc["bbox"][:4])
        except (AttributeError, KeyError, TypeError, ValueError):
            continue
        if len(box) == 4:
            boxes.append((label, box))
    return _render_response(
        doc_preview.render_page_with_highlights,
        request.args.get("doc_id", ""), page_no, boxes, request.args.get("selected") or None,
    )


# Logs + lifecycle --------------------------------------------------------------
@app.route("/api/logs")
def stream_logs():
    """SSE endpoint — streams log lines to the UI."""
    def sse(line: str) -> str:
        # Multi-line messages must use repeated "data:" prefixes per SSE spec.
        return "data: " + line.replace("\n", "\ndata: ") + "\n\n"

    def generate():
        q: queue.Queue = queue.Queue(maxsize=200)
        with _log_lock:
            buffered = list(_log_buffer)
            _log_subscribers.append(q)
        try:
            for line in buffered:
                yield sse(line)
            while True:
                try:
                    yield sse(q.get(timeout=30))
                except queue.Empty:
                    yield ": keepalive\n\n"
        finally:
            with _log_lock:
                if q in _log_subscribers:
                    _log_subscribers.remove(q)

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
    # Rows the watcher couldn't save yet (workbook open in Excel) live only in
    # memory — give them one last chance before the process goes away.
    unsaved = _watcher.flush()
    if unsaved:
        logger.warning("Quitting with %d extracted row(s) not saved to the workbook.", unsaved)
    doc_preview.cleanup()  # atexit won't run under os._exit
    os._exit(0)


# ── Auto-extract from a watched folder ──────────────────────────────────────
_watcher = FolderWatcher(
    extract_fn=_watch_extract,
    models_fn=lambda: list(_usable_models),
    config_read=config_store.read,
    config_write=config_store.write_key,
    notify_fn=tray.notify,
)
_pick_lock = threading.Lock()  # one native dialog at a time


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
    if "enabled" in changes:
        changes["enabled"] = bool(changes["enabled"])
    if "column_order" in changes and not isinstance(changes["column_order"], dict):
        return jsonify({"error": "column_order must be an object."}), 400
    folder_after = changes["folder"] if "folder" in changes else _watcher.settings()["folder"]
    if changes.get("enabled") and not folder_after:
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
    # Repeated clicks would otherwise stack dialogs hidden behind the browser.
    if not _pick_lock.acquire(blocking=False):
        return jsonify({"error": "A picker window is already open — finish or cancel it first."}), 409
    try:
        path = native.native_pick("folder" if kind == "folder" else "excel", _watcher.settings()["folder"])
    except Exception as e:  # noqa: BLE001
        return jsonify({"error": str(e)}), 500
    finally:
        _pick_lock.release()
    return jsonify({"path": path} if path else {"cancelled": True})


@app.route("/api/watch/open", methods=["POST"])
def api_watch_open():
    """Open the workbook (or the folder) in the OS's default app."""
    what = (request.get_json(silent=True) or {}).get("what")
    s = _watcher.settings()
    target = os.path.expanduser(s["folder"] if what == "folder" else s["excel"])
    if not target or not os.path.exists(target):
        return jsonify({"error": "Nothing there yet — it's created when the first PDF is extracted."}), 404
    try:
        native.open_with_os(target)
    except Exception as e:  # noqa: BLE001
        return jsonify({"error": f"Could not open it: {e}"}), 500
    return jsonify({"ok": True})


# ── Startup ─────────────────────────────────────────────────────────────────
def _port_open(host: str, port: int, timeout: float = 0.5) -> bool:
    """True if something is already listening on host:port."""
    import socket
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.settimeout(timeout)
        return s.connect_ex((host, port)) == 0


def _open_browser_when_ready(url: str, host: str, port: int, timeout: float = 15.0) -> None:
    """Poll until the server is accepting connections, then open the browser."""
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


def main() -> None:
    import signal
    import webbrowser

    host, port = "127.0.0.1", 5001
    url = f"http://{host}:{port}"

    if _port_open(host, port):
        # Already running (e.g. a previous launch) — just focus a browser tab.
        print(f"{url} is already running — opening browser.")
        webbrowser.open(url)
        sys.exit(0)

    try:
        _ensure_remote_password()
    except OSError as e:
        print(f"Could not create a remote-access password: {e}")
    _watcher.start()  # resumes watching if it was on last time
    print(f"Insurance PDF extractor running at {url}")
    print("Opening in your default browser. (Ctrl+C here, or Quit in the tray menu, to stop)")
    threading.Thread(target=_open_browser_when_ready, args=(url, host, port), daemon=True).start()

    # The tray icon needs the main thread (AppKit on macOS), so Flask serves
    # from a background thread. Ctrl+C must still stop the app even while a
    # native run loop owns the main thread, hence the default SIGINT action.
    server = threading.Thread(target=_serve, args=(host, port), name="http", daemon=True)
    server.start()
    signal.signal(signal.SIGINT, signal.SIG_DFL)
    shown = tray.run_tray(
        url, _watcher, os.path.join(ASSETS_DIR, "icon.png"),
        on_quit=_stop_server, open_with_os=native.open_with_os,
    )
    if not shown:
        server.join()  # no tray on this desktop — run until killed


if __name__ == "__main__":
    main()
