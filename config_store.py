"""Small JSON settings file in the user's home directory (~/.pdfxl_config.json).

Holds the Gemini API key saved from the UI and the folder-watch settings.
"""
from __future__ import annotations

import json
import os
import threading

CONFIG_PATH = os.path.join(os.path.expanduser("~"), ".pdfxl_config.json")
_LOCK = threading.Lock()


def read() -> dict:
    try:
        with open(CONFIG_PATH, encoding="utf-8") as f:
            cfg = json.load(f)
        return cfg if isinstance(cfg, dict) else {}
    except (OSError, ValueError):
        return {}


def write_key(config_key: str, value) -> None:
    """Set (or drop, when None/empty) one entry in the config file.

    Written to a temp file and swapped in, so a crash or full disk mid-write
    can't truncate the file and silently lose the saved API key. The file is
    owner-only because it holds that key.
    """
    with _LOCK:
        cfg = read()
        if value:
            cfg[config_key] = value
        else:
            cfg.pop(config_key, None)
        tmp = CONFIG_PATH + ".tmp"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(cfg, f, indent=2)
        os.replace(tmp, CONFIG_PATH)


# ── Gemini API key ──────────────────────────────────────────────────────────
# The env var wins; otherwise a key saved from the UI.
def _env_gemini_key() -> str:
    return os.environ.get("GEMINI_API_KEY") or os.environ.get("GOOGLE_API_KEY") or ""


def gemini_key() -> str:
    return _env_gemini_key() or str(read().get("gemini_api_key") or "")


def save_gemini_key(key: str) -> None:
    write_key("gemini_api_key", key)


def gemini_key_info() -> dict:
    """Describe the configured key for the settings UI (never the key itself)."""
    env_key = _env_gemini_key()
    key = env_key or str(read().get("gemini_api_key") or "")
    if not key:
        return {"key_set": False, "masked": "", "source": ""}
    masked = key[:4] + "…" + key[-4:] if len(key) > 12 else "•••"
    return {"key_set": True, "masked": masked, "source": "env" if env_key else "saved"}
