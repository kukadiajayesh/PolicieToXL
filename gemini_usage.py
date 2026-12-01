"""Per-model Gemini usage tracking and learned rate limits.

Google's API reports neither your quota nor how much of it is left, so:
  * usage is what *this app* sent: requests and input tokens per model, over
    the last 60 s (per-minute limits) and since midnight Pacific (Google resets
    daily quotas then);
  * limits are learned from 429 responses, whose QuotaFailure details name the
    exact limit that was hit (e.g. 20 requests/day for gemini-x on free tier).

Usage of the same key by other apps isn't visible here. Daily counts and
learned limits persist across restarts in ~/.pdfxl_usage.json.
"""
from __future__ import annotations

import collections
import json
import os
import threading
import time
from datetime import datetime, timedelta, timezone

_PATH = os.path.join(os.path.expanduser("~"), ".pdfxl_usage.json")
_lock = threading.Lock()
_minute: dict[str, collections.deque] = collections.defaultdict(collections.deque)  # model → (ts, tokens)
_state: dict = {}  # {"day": "YYYY-MM-DD", "models": {m: {"rpd": n, "tpd": n}}, "limits": {m: {...}}, "retry_until": {m: ts}}


def _pacific_day() -> str:
    try:
        from zoneinfo import ZoneInfo
        now = datetime.now(ZoneInfo("America/Los_Angeles"))
    except Exception:  # no tz database (e.g. frozen Windows build) — PST approximation
        now = datetime.now(timezone(timedelta(hours=-8)))
    return now.strftime("%Y-%m-%d")


def _load() -> None:
    global _state
    if _state:
        return
    try:
        with open(_PATH, encoding="utf-8") as f:
            loaded = json.load(f)
    except (OSError, ValueError):
        loaded = {}
    _state = loaded if isinstance(loaded, dict) else {}
    for k in ("models", "limits", "retry_until"):
        if not isinstance(_state.get(k), dict):
            _state[k] = {}
    _state.setdefault("day", _pacific_day())


def _roll_day() -> None:
    day = _pacific_day()
    if _state.get("day") != day:
        _state["day"] = day
        _state["models"] = {}


def _save() -> None:
    tmp = _PATH + ".tmp"
    try:
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(_state, f)
        os.replace(tmp, _PATH)
    except OSError:
        pass  # usage display is best-effort; never break extraction over it


def _trim(q: collections.deque, now: float) -> None:
    while q and now - q[0][0] > 60:
        q.popleft()


def record(model: str, input_tokens: int) -> None:
    """Count one successful request to `model`."""
    now = time.time()
    with _lock:
        _load()
        _roll_day()
        q = _minute[model]
        _trim(q, now)  # keep only the last minute, even if no one reads it
        q.append((now, int(input_tokens or 0)))
        day = _state["models"].setdefault(model, {"rpd": 0, "tpd": 0})
        day["rpd"] += 1
        day["tpd"] += int(input_tokens or 0)
        _save()


def _limit_kind(quota_id: str, metric: str) -> str | None:
    s = f"{quota_id} {metric}".lower()
    per = "day" if "perday" in s or "per_day" in s else "minute" if "perminute" in s or "per_minute" in s else None
    if not per:
        return None
    what = "t" if "token" in s else "r"
    return f"{what}p{per[0]}"  # rpm / rpd / tpm / tpd


def record_rate_limit(model: str, error_body: dict) -> list[dict]:
    """Learn limits from a 429 body. Returns the violated limits, for the message."""
    err = (error_body or {}).get("error") or {}
    hit, retry = [], None
    for d in err.get("details") or []:
        t = d.get("@type", "")
        if t.endswith("QuotaFailure"):
            for v in d.get("violations") or []:
                kind = _limit_kind(v.get("quotaId", ""), v.get("quotaMetric", ""))
                m = (v.get("quotaDimensions") or {}).get("model") or model
                try:
                    value = int(v.get("quotaValue"))
                except (TypeError, ValueError):
                    value = None
                if kind and value:
                    hit.append({"model": m, "kind": kind, "limit": value})
        elif t.endswith("RetryInfo"):
            try:
                retry = float(str(d.get("retryDelay", "")).rstrip("s"))
            except ValueError:
                pass
    with _lock:
        _load()
        for h in hit:
            _state["limits"].setdefault(h["model"], {})[h["kind"]] = h["limit"]
        if retry:
            _state["retry_until"][model] = time.time() + retry
        if hit or retry:
            _save()
    return hit


def snapshot(models: list[str]) -> dict:
    """Usage + known limits for each model, for the UI."""
    now = time.time()
    out = {}
    with _lock:
        _load()
        _roll_day()
        for m in models:
            q = _minute.get(m) or collections.deque()
            _trim(q, now)
            day = _state["models"].get(m, {})
            until = _state["retry_until"].get(m, 0)
            out[m] = {
                "used": {
                    "rpm": len(q),
                    "tpm": sum(t for _, t in q),
                    "rpd": day.get("rpd", 0),
                    "tpd": day.get("tpd", 0),
                },
                "limits": dict(_state["limits"].get(m, {})),
                "retry_in": max(0, round(until - now)) if until > now else 0,
            }
    return {"day": _state["day"], "models": out}


def snapshot_all() -> dict:
    """snapshot() for every model with usage today or a learned limit."""
    with _lock:
        _load()
        _roll_day()
        names = set(_state["models"]) | set(_state["limits"]) | {m for m, q in _minute.items() if q}
    return snapshot(sorted(names))
