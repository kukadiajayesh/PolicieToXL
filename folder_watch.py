"""Watch a folder for PDFs, extract each new one and append it to an Excel file.

Runs as a background thread inside the server, one file at a time (keeps well
inside Gemini rate limits). A PDF counts as done once its file name is in the
workbook's "Source File" column, so the workbook itself is the record of what
has been processed: delete a row there and that PDF is extracted again.

Rows go to one sheet per document type ("Insurance", "Vehicle Fitness"). An
existing sheet's header row decides the column order, so reordering columns in
Excel is respected; new sheets use the order the UI last sent.
"""
from __future__ import annotations

import collections
import logging
import os
import threading
import time

logger = logging.getLogger(__name__)

INSURANCE_COLUMNS = [
    "Party Name", "Insurance Company", "Policy No.", "Reg Number",
    "Type of Insurance", "Premium", "Date Start", "End Date",
    "NCB (applied this yr)", "Source File",
]
FITNESS_COLUMNS = ["Vehicle No", "Date", "Start Date", "Expiry Date", "Source File"]
SHEETS = {"Insurance": INSURANCE_COLUMNS, "Vehicle Fitness": FITNESS_COLUMNS}

_POLL_SECONDS = 5
_SETTLE_SECONDS = 3      # a file must be unchanged this long (still copying otherwise)
_RATE_LIMIT_PAUSE = 60   # every model rate-limited → wait before trying again


def default_excel_path(folder: str) -> str:
    return os.path.join(folder, "Extracted Policies.xlsx")


def _is_retryable(exc: BaseException) -> bool:
    """Another model / a later attempt may succeed (see extract_policies.GeminiError)."""
    return bool(getattr(exc, "retryable", False))


class FolderWatcher:
    def __init__(self, extract_fn, models_fn, config_read, config_write, notify_fn=None):
        """
        extract_fn(path, model) -> row dict (raises RuntimeError on failure)
        models_fn() -> model names to fall back through, best first
        config_read() -> dict, config_write(key, value) -> None  (persistence)
        notify_fn(title, message) -> None  (desktop notifications; optional)
        """
        self._notify = notify_fn or (lambda title, message: None)
        self._extract = extract_fn
        self._models = models_fn
        self._cfg_read = config_read
        self._cfg_write = config_write
        self._lock = threading.Lock()
        self._flush_lock = threading.Lock()  # one workbook writer at a time (watcher vs. quit)
        self._wake = threading.Event()
        self._thread: threading.Thread | None = None
        self._seen: dict[str, tuple[int, float, float]] = {}  # path → (size, mtime, first seen unchanged)
        self._failed: dict[str, tuple[float, str]] = {}       # name → (mtime when it failed, error)
        self._pending_rows: list[tuple[str, dict]] = []       # rows waiting for the workbook to be writable
        self._done_cache: tuple[str, float, set[str]] | None = None
        self._events: collections.deque = collections.deque(maxlen=60)
        self._current: str | None = None
        self._current_model: str | None = None
        self._paused_until = 0.0
        self._last_error = ""
        self._queue_size = 0
        self._processed_session = 0

    # ── settings ────────────────────────────────────────────────────────────
    def settings(self) -> dict:
        c = self._cfg_read()
        folder = c.get("watch_folder") or ""
        return {
            "folder": folder,
            "excel": c.get("watch_excel") or (default_excel_path(folder) if folder else ""),
            "enabled": bool(c.get("watch_enabled")) and bool(folder),
            "model": c.get("watch_model") or "",
            "column_order": c.get("watch_column_order") or {},
        }

    def configure(self, **changes) -> dict:
        keymap = {"folder": "watch_folder", "excel": "watch_excel", "enabled": "watch_enabled",
                  "model": "watch_model", "column_order": "watch_column_order"}
        if "folder" in changes and "excel" not in changes:
            self._cfg_write("watch_excel", None)  # new folder → its default workbook
        for k, v in changes.items():
            if k in keymap and v is not None:
                self._cfg_write(keymap[k], v)
        if "folder" in changes or "excel" in changes:
            with self._lock:
                self._failed.clear()
                self._seen.clear()
                self._done_cache = None
        self.start()
        self._wake.set()
        return self.status()

    def retry_failed(self) -> None:
        with self._lock:
            self._failed.clear()
            self._paused_until = 0
        self._wake.set()

    # ── status for the UI ──────────────────────────────────────────────────
    def status(self) -> dict:
        s = self.settings()
        with self._lock:
            return {
                **s,
                "running": s["enabled"] and self._thread is not None and self._thread.is_alive(),
                "current": self._current,
                "current_model": self._current_model,
                "queued": self._queue_size,
                "failed": [{"name": n, "error": e} for n, (_, e) in sorted(self._failed.items())],
                "unsaved_rows": len(self._pending_rows),
                "paused_for": max(0, round(self._paused_until - time.time())),
                "last_error": self._last_error,
                "processed_session": self._processed_session,
                "events": list(self._events)[::-1],
            }

    def _event(self, kind: str, name: str, detail: str = "", model: str = "") -> None:
        with self._lock:
            self._events.append({"t": time.time(), "kind": kind, "name": name,
                                 "detail": detail, "model": model})

    # ── thread ─────────────────────────────────────────────────────────────
    def start(self) -> None:
        with self._lock:
            if self._thread and self._thread.is_alive():
                return
            self._thread = threading.Thread(target=self._run, name="folder-watch", daemon=True)
            self._thread.start()

    def _run(self) -> None:
        while True:
            try:
                self._tick()
            except Exception as e:  # noqa: BLE001 — never let the watcher die
                logger.exception("Folder watch error")
                with self._lock:
                    self._last_error = str(e)
            self._wake.wait(_POLL_SECONDS)
            self._wake.clear()

    def _tick(self) -> None:
        s = self.settings()
        if not s["enabled"]:
            with self._lock:
                self._queue_size = 0
            return
        folder, excel = os.path.expanduser(s["folder"]), os.path.expanduser(s["excel"])
        if not os.path.isdir(folder):
            with self._lock:
                self._last_error = f"Folder not found: {folder}"
                self._queue_size = 0
            return

        self._flush_pending(excel, s["column_order"])
        if time.time() < self._paused_until:
            return

        todo = self._ready_files(folder, excel)
        with self._lock:
            self._queue_size = len(todo)
            self._last_error = "" if not self._pending_rows else self._last_error
        if not todo:
            return
        names = [os.path.basename(p) for p in todo]
        self._notify(
            "New PDF found" if len(todo) == 1 else f"{len(todo)} new PDFs found",
            f"Processing {names[0]}" if len(todo) == 1 else f"Processing {names[0]} and {len(todo) - 1} more",
        )
        with self._lock:
            failed_before = set(self._failed)
        done = 0
        for path in todo:
            if not self.settings()["enabled"]:
                break
            before = self._processed_session
            if not self._process(path, excel, s):
                self._notify("Paused — rate limit", "Every Gemini model is rate-limited. Retrying in a minute.")
                break  # rate-limited on every model: pause, keep the rest queued
            done += self._processed_session - before
            with self._lock:
                self._queue_size = max(0, self._queue_size - 1)
        with self._lock:
            failed = [n for n in self._failed if n not in failed_before and n in names]
        book = os.path.basename(excel)
        if done or failed:
            if done == 1 and not failed and len(todo) == 1:
                msg = f"{names[0]} added to {book}"
            else:
                msg = f"{done} PDF{'s' if done != 1 else ''} added to {book}"
                if failed:
                    msg += f" · {len(failed)} failed"
            self._notify("Finished" if not failed else "Finished with errors", msg)

    def _ready_files(self, folder: str, excel: str) -> list[str]:
        """New PDFs that have finished copying and aren't in the workbook yet."""
        done = self._done_names(excel)
        now = time.time()
        ready = []
        present = set()
        for entry in sorted(os.scandir(folder), key=lambda e: e.name.lower()):
            if not entry.name.lower().endswith(".pdf") or entry.name.startswith((".", "~$")):
                continue
            try:
                if not entry.is_file():
                    continue
                st = entry.stat()
            except OSError:
                continue  # deleted/renamed between listing and stat
            present.add(entry.path)
            if entry.name in done:
                continue
            failed = self._failed.get(entry.name)
            if failed and failed[0] == st.st_mtime:
                continue  # failed before and unchanged since — wait for "Retry failed"
            prev = self._seen.get(entry.path)
            if not prev or prev[0] != st.st_size or prev[1] != st.st_mtime:
                self._seen[entry.path] = (st.st_size, st.st_mtime, now)
                continue
            if now - prev[2] >= _SETTLE_SECONDS and now - st.st_mtime >= _SETTLE_SECONDS:
                ready.append(entry.path)
        # Forget files that have left the folder so this map can't grow forever.
        for gone in [p for p in self._seen if p not in present]:
            del self._seen[gone]
        return ready

    def _process(self, path: str, excel: str, s: dict) -> bool:
        name = os.path.basename(path)
        models = [m for m in [s["model"], *self._models()] if m]
        models = list(dict.fromkeys(models)) or [""]
        last_err, retryable = "", False
        for model in models:
            with self._lock:
                self._current, self._current_model = name, model or "default"
            try:
                row = self._extract(path, model)
            except Exception as e:  # noqa: BLE001
                last_err, retryable = str(e), _is_retryable(e)
                if retryable:
                    continue
                break
            else:
                with self._lock:
                    self._current = self._current_model = None
                    self._failed.pop(name, None)
                    self._processed_session += 1
                self._append(excel, row, s["column_order"])
                self._event("done", name, row.get("Document Type") or "", model)
                return True

        with self._lock:
            self._current = self._current_model = None
        if retryable:
            with self._lock:
                self._paused_until = time.time() + _RATE_LIMIT_PAUSE
                self._last_error = "All models are rate-limited — pausing for a minute."
            self._event("paused", name, last_err)
            return False
        try:
            mtime = os.stat(path).st_mtime
        except OSError:
            mtime = 0
        with self._lock:
            self._failed[name] = (mtime, last_err or "Failed")
        self._event("error", name, last_err)
        return True

    # ── workbook ───────────────────────────────────────────────────────────
    def _done_names(self, excel: str) -> set[str]:
        try:
            mtime = os.stat(excel).st_mtime
        except OSError:
            mtime = None
        pending = {r.get("Source File") for _, r in self._pending_rows}
        if self._done_cache and self._done_cache[0] == excel and self._done_cache[1] == mtime:
            return self._done_cache[2] | pending
        names: set[str] = set()
        if mtime is not None:
            from openpyxl import load_workbook
            try:
                wb = load_workbook(excel, read_only=True)
                for ws in wb.worksheets:
                    rows = ws.iter_rows(values_only=True)
                    header = next(rows, None) or ()
                    if "Source File" not in header:
                        continue
                    i = header.index("Source File")
                    names.update(str(r[i]) for r in rows if i < len(r) and r[i])
                wb.close()
            except Exception as e:  # noqa: BLE001 — unreadable workbook: don't redo everything
                with self._lock:
                    self._last_error = f"Could not read {os.path.basename(excel)}: {e}"
                return (self._done_cache[2] if self._done_cache else set()) | pending
        self._done_cache = (excel, mtime, names)
        return names | pending

    def _append(self, excel: str, row: dict, column_order: dict) -> None:
        clean = {k: v for k, v in row.items() if not k.startswith("_")}
        sheet = "Vehicle Fitness" if clean.get("Document Type") == "Vehicle Fitness" else "Insurance"
        with self._lock:
            self._pending_rows.append((sheet, clean))
        self._flush_pending(excel, column_order)

    def flush(self) -> int:
        """Try to save rows still waiting for the workbook. Returns how many remain."""
        s = self.settings()
        if s["excel"]:
            self._flush_pending(os.path.expanduser(s["excel"]), s["column_order"])
        with self._lock:
            return len(self._pending_rows)

    def _flush_pending(self, excel: str, column_order: dict) -> None:
        with self._flush_lock:
            self._flush_pending_locked(excel, column_order)

    def _flush_pending_locked(self, excel: str, column_order: dict) -> None:
        with self._lock:
            rows = list(self._pending_rows)
        if not rows:
            return
        from openpyxl import Workbook, load_workbook

        try:
            if os.path.exists(excel):
                wb = load_workbook(excel)
            else:
                os.makedirs(os.path.dirname(os.path.abspath(excel)), exist_ok=True)
                wb = Workbook()
                wb.remove(wb.active)
            for sheet, row in rows:
                if sheet in wb.sheetnames:
                    ws = wb[sheet]
                    header = [c.value for c in ws[1]] if ws.max_row >= 1 else []
                else:
                    ws = wb.create_sheet(sheet)
                    header = []
                if not any(header):
                    base = SHEETS[sheet]
                    saved = [c for c in (column_order.get(sheet) or []) if c in base]
                    header = saved + [c for c in base if c not in saved]
                    for i, col in enumerate(header, 1):
                        ws.cell(row=1, column=i, value=col)
                ws.append([row.get(col, "") if col else "" for col in header])
                # Extracted values come from untrusted PDFs: a value starting
                # with "=" must stay text, or openpyxl writes it as a live
                # formula (=HYPERLINK(...), DDE payloads, ...).
                for cell in ws[ws.max_row]:
                    if isinstance(cell.value, str) and cell.value.startswith("="):
                        cell.data_type = "s"
            tmp = excel + ".tmp.xlsx"
            try:
                wb.save(tmp)
                os.replace(tmp, excel)
            finally:
                if os.path.exists(tmp):
                    os.remove(tmp)
        except PermissionError:
            with self._lock:
                self._last_error = (
                    f"{os.path.basename(excel)} is open in another program — "
                    f"{len(rows)} row(s) will be saved once it's closed."
                )
            return
        except Exception as e:  # noqa: BLE001
            with self._lock:
                self._last_error = f"Could not save {os.path.basename(excel)}: {e}"
            return
        with self._lock:
            del self._pending_rows[: len(rows)]
            self._done_cache = None
            if self._last_error.endswith("once it's closed."):
                self._last_error = ""
