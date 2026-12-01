"""Menu-bar / system-tray icon and desktop notifications.

macOS (menu bar), Windows (notification area) and Linux (AppIndicator, GTK or
plain X11 tray — whatever pystray finds) all get the same menu:

    Insurance Policy Extractor — <status>
    ─────────────
    Open Insurance Policy Extractor
    Start / Stop watching
    Open watch folder
    ─────────────
    Quit

The tray must own the main thread (AppKit requires it on macOS), so app.py runs
Flask on a background thread when the tray is up. If no tray is available (a
Linux desktop without a tray, a headless box, PDFXL_NO_TRAY=1), run_tray()
returns False and the server simply keeps running without one.
"""
from __future__ import annotations

import logging
import os
import shutil
import subprocess
import sys
import threading
import time

logger = logging.getLogger(__name__)

APP_NAME = "Insurance Policy Extractor"
_icon = None  # the live pystray.Icon, used for notifications on Windows/Linux


def _system_env() -> dict:
    """Environment for system tools: a frozen Linux build's LD_LIBRARY_PATH
    points at bundled libs that break binaries like notify-send."""
    env = dict(os.environ)
    if getattr(sys, "frozen", False) and sys.platform.startswith("linux"):
        orig = env.get("LD_LIBRARY_PATH_ORIG")
        if orig is not None:
            env["LD_LIBRARY_PATH"] = orig
        else:
            env.pop("LD_LIBRARY_PATH", None)
    return env


# ── notifications ───────────────────────────────────────────────────────────
def notify(title: str, message: str) -> None:
    """Best-effort desktop notification. Never raises."""
    try:
        if sys.platform == "darwin":
            esc = lambda v: v.replace("\\", "\\\\").replace('"', '\\"')
            subprocess.Popen(
                ["osascript", "-e",
                 f'display notification "{esc(message)}" with title "{esc(APP_NAME)}" subtitle "{esc(title)}"'],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
            return
        if sys.platform.startswith("linux") and shutil.which("notify-send"):
            subprocess.Popen(
                ["notify-send", "--app-name", APP_NAME, title, message],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=_system_env(),
            )
            return
        if _icon is not None and getattr(_icon, "HAS_NOTIFICATION", False):
            _icon.notify(message, title)  # Windows balloon/toast
    except Exception:  # noqa: BLE001
        logger.debug("Notification failed", exc_info=True)


# ── icon image ──────────────────────────────────────────────────────────────
_MAC_PT = 18          # menu-bar glyph size in points
_MAC_SCALE = 2        # drawn at 2× for Retina


def _mac_glyph(state: str):
    """Flat monochrome menu-bar glyph (used as a macOS template image, so the
    system tints it for light/dark menu bars). Status is shown by shape:
    idle = document, watching = document + solid dot, busy = document + ring.
    """
    from PIL import Image, ImageDraw

    n = _MAC_PT * _MAC_SCALE  # 36 px canvas
    k = _MAC_SCALE
    img = Image.new("RGBA", (n, n), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    ink = (0, 0, 0, 255)
    w = int(1.5 * k)
    # Document with a folded corner.
    x0, y0, x1, y1, fold = 3 * k, 1.5 * k, 13 * k, 16.5 * k, 3.5 * k
    d.line([(x0, y0), (x1 - fold, y0), (x1, y0 + fold), (x1, y1), (x0, y1), (x0, y0)], fill=ink, width=w, joint="curve")
    d.line([(x1 - fold, y0), (x1 - fold, y0 + fold), (x1, y0 + fold)], fill=ink, width=w, joint="curve")
    for y in (8 * k, 11 * k):
        d.line([(x0 + 2.5 * k, y), (x1 - 2.5 * k, y)], fill=ink, width=w)
    # Status badge, bottom-right, with a transparent gap around it.
    if state in ("watching", "busy"):
        cx, cy, r = 13.5 * k, 13.5 * k, 3.6 * k
        d.ellipse((cx - r - 1.4 * k, cy - r - 1.4 * k, cx + r + 1.4 * k, cy + r + 1.4 * k), fill=(0, 0, 0, 0))
        if state == "watching":
            d.ellipse((cx - r, cy - r, cx + r, cy + r), fill=ink)
        else:
            d.ellipse((cx - r, cy - r, cx + r, cy + r), outline=ink, width=w)
    return img


def _use_mac_template_images(icon) -> None:
    """Make pystray's macOS backend show the glyph crisp (2× data at 18 pt)
    and as a template image instead of a fixed-colour, 1× bitmap."""
    import io
    import types

    import AppKit
    import Foundation

    def _assert_image(self):
        if self._icon_image is not None:
            return
        buf = io.BytesIO()
        self.icon.save(buf, "png")
        image = AppKit.NSImage.alloc().initWithData_(Foundation.NSData(buf.getvalue()))
        image.setSize_((_MAC_PT, _MAC_PT))
        image.setTemplate_(True)
        self._icon_image = image
        self._status_item.button().setImage_(image)

    icon._assert_image = types.MethodType(_assert_image, icon)


def _icon_image(base_path: str, state: str):
    """macOS: flat template glyph. Elsewhere: app icon with a status dot
    (green = watching, amber = busy/paused, none = idle)."""
    if sys.platform == "darwin":
        return _mac_glyph(state)
    from PIL import Image, ImageDraw

    size = 64
    try:
        img = Image.open(base_path).convert("RGBA").resize((size, size), Image.LANCZOS)
    except OSError:
        img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        d = ImageDraw.Draw(img)
        d.rounded_rectangle((10, 4, 54, 60), radius=8, fill=(217, 119, 87, 255))
        for y in (20, 30, 40):
            d.line((18, y, 46, y), fill="white", width=4)
    colour = {"watching": (47, 207, 143, 255), "busy": (242, 177, 60, 255)}.get(state)
    if colour:
        d = ImageDraw.Draw(img)
        d.ellipse((38, 38, 63, 63), fill=(255, 255, 255, 255))
        d.ellipse((42, 42, 59, 59), fill=colour)
    return img


# ── tray ────────────────────────────────────────────────────────────────────
def _on_ui_thread(fn) -> None:
    """Run fn on the tray's UI thread.

    AppKit (macOS) and GTK (Linux AppIndicator/GTK backends) abort the process
    if a status item or menu is changed from any other thread; the Windows and
    plain-X11 backends are thread-safe and run fn directly.
    """
    backend = type(_icon).__module__ if _icon is not None else ""
    if sys.platform == "darwin":
        from PyObjCTools import AppHelper
        AppHelper.callAfter(fn)
    elif backend.endswith(("_gtk", "_appindicator")):
        from gi.repository import GLib
        GLib.idle_add(lambda: (fn(), False)[1])
    else:
        fn()


def run_tray(url: str, watcher, icon_path: str, on_quit, open_with_os) -> bool:
    """Show the tray icon and block until Quit. False if no tray is available."""
    global _icon
    if os.environ.get("PDFXL_NO_TRAY"):
        return False
    try:
        import pystray
    except Exception as e:  # noqa: BLE001
        logger.warning("Tray icon unavailable (%s) — running without it.", e)
        return False

    import webbrowser

    def state() -> tuple[str, str]:
        s = watcher.status()
        if not s["enabled"]:
            return "idle", "Ready" if s["folder"] else "Ready · no watch folder set"
        if s["current"]:
            more = f" (+{s['queued'] - 1} queued)" if s["queued"] > 1 else ""
            return "busy", f"Extracting {s['current']}{more}"
        if s["paused_for"]:
            return "busy", f"Rate-limited · resuming in {s['paused_for']}s"
        return "watching", "Watching for new PDFs"

    def toggle(icon, item):
        s = watcher.status()
        if s["enabled"]:
            watcher.configure(enabled=False)
        elif s["folder"]:
            watcher.configure(enabled=True)
        refresh(force=True)

    def open_home(icon, item):
        # The OS opener (open / startfile / xdg-open) rather than webbrowser,
        # which a BROWSER env var can silently redirect.
        try:
            open_with_os(url)
        except Exception:  # noqa: BLE001
            webbrowser.open(url)

    def open_folder(icon, item):
        folder = watcher.settings()["folder"]
        if folder and os.path.isdir(folder):
            open_with_os(folder)

    def quit_app(icon, item):
        icon.visible = False
        icon.stop()
        on_quit()

    menu = pystray.Menu(
        pystray.MenuItem(lambda item: f"{APP_NAME} — {state()[1]}", None, enabled=False),
        pystray.Menu.SEPARATOR,
        pystray.MenuItem(f"Open {APP_NAME}", open_home, default=True),
        pystray.MenuItem(
            lambda item: "Stop watching" if watcher.settings()["enabled"] else "Start watching",
            toggle,
            enabled=lambda item: bool(watcher.settings()["folder"]),
        ),
        pystray.MenuItem("Open watch folder", open_folder,
                         enabled=lambda item: bool(watcher.settings()["folder"])),
        pystray.Menu.SEPARATOR,
        pystray.MenuItem("Quit", quit_app),
    )

    last = {"state": None, "text": None}

    def refresh(force=False):
        if _icon is None:
            return
        st, text = state()
        if force or st != last["state"]:
            _icon.icon = _icon_image(icon_path, st)
        if force or text != last["text"]:
            _icon.title = f"{APP_NAME} — {text}"
            try:
                _icon.update_menu()
            except Exception:  # noqa: BLE001 — some backends have static menus
                pass
        last.update(state=st, text=text)

    def safe_refresh():
        try:
            refresh()
        except Exception:  # noqa: BLE001
            logger.debug("Tray refresh failed", exc_info=True)

    def refresher():
        while _icon is not None:
            time.sleep(1.5)
            _on_ui_thread(safe_refresh)

    def setup(icon):
        icon.visible = True
        threading.Thread(target=refresher, name="tray-refresh", daemon=True).start()

    try:
        _icon = pystray.Icon("pdfxl", _icon_image(icon_path, state()[0]), f"{APP_NAME} — {state()[1]}", menu)
        if sys.platform == "darwin":
            _use_mac_template_images(_icon)
        _icon.run(setup=setup)  # blocks until icon.stop()
        return True
    except Exception as e:  # noqa: BLE001 — no tray on this desktop: keep the server going
        logger.warning("Tray icon could not start (%s) — running without it.", e)
        _icon = None
        return False
