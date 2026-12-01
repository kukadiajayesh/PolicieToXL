"""OS integration: native folder / save-file dialogs and "open with default app".

Shared by the Flask server (app.py) and the tray icon (tray.py).
"""
from __future__ import annotations

import base64
import os
import subprocess
import sys

DEFAULT_WORKBOOK_NAME = "Extracted Policies.xlsx"


def system_env() -> dict:
    """Environment for launching OS tools (dialogs, file openers, notify-send).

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


def open_with_os(target: str) -> None:
    """Open a file, folder or URL with the OS's default handler."""
    if sys.platform == "darwin":
        subprocess.Popen(["open", target])
    elif sys.platform == "win32":
        os.startfile(target)  # noqa: S606
    else:
        subprocess.Popen(["xdg-open", target], env=system_env())


def native_pick(kind: str, default_dir: str = "") -> str | None:
    """Show the OS's folder (kind="folder") or save-file dialog. None if cancelled.

    macOS: AppleScript. Windows: WinForms via PowerShell (5.1 ships with every
    supported Windows; 2.0 on Windows 7 works too). Linux: zenity, then
    kdialog. When none is available, the UI's text field is the way in.
    """
    default_dir = default_dir if default_dir and os.path.isdir(default_dir) else os.path.expanduser("~")
    if sys.platform == "darwin":
        return _pick_macos(kind, default_dir)
    if sys.platform == "win32":
        return _pick_windows(kind, default_dir)
    return _pick_linux(kind, default_dir)


_RUN = dict(capture_output=True, timeout=900)


def _pick_macos(kind: str, default_dir: str) -> str | None:
    def q(v: str) -> str:  # AppleScript string escape
        return v.replace("\\", "\\\\").replace('"', '\\"')

    if kind == "folder":
        script = (
            'return POSIX path of (choose folder with prompt "Choose the folder to watch for PDFs:" '
            f'default location POSIX file "{q(default_dir)}")'
        )
    else:
        script = (
            'return POSIX path of (choose file name with prompt "Save extracted data to:" '
            f'default name "{DEFAULT_WORKBOOK_NAME}" default location POSIX file "{q(default_dir)}")'
        )
    r = subprocess.run(["osascript", "-e", script], text=True, env=system_env(), **_RUN)
    out = (r.stdout or "").strip()
    return out if r.returncode == 0 and out else None


# The dialog is opened by a background process, so Windows' foreground lock can
# leave it hidden behind the browser (or never activated). Show a transparent
# 1x1 TopMost owner at screen centre (the dialog centres on its owner, so it
# must be on-screen), tap Alt (which lifts the foreground lock), then activate
# the owner so the dialog opens in front with focus.
_WIN_OWNER = (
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


def _pick_windows(kind: str, default_dir: str) -> str | None:
    def q(v: str) -> str:  # PowerShell single-quoted string escape
        return v.replace("'", "''")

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
            f"$d.FileName='{q(DEFAULT_WORKBOOK_NAME)}';$d.InitialDirectory='{q(default_dir)}';"
            "if($d.ShowDialog($o) -eq 'OK'){[Console]::Out.Write($d.FileName)}"
        )
    ps = (
        "[Console]::OutputEncoding=[Text.Encoding]::UTF8;"  # non-ASCII folder names
        "Add-Type -AssemblyName System.Windows.Forms;" + _WIN_OWNER + body
    )
    r = subprocess.run(
        # -EncodedCommand (UTF-16LE base64) sidesteps Windows command-line quote mangling.
        ["powershell", "-NoProfile", "-NonInteractive", "-STA", "-ExecutionPolicy", "Bypass",
         "-EncodedCommand", base64.b64encode(ps.encode("utf-16-le")).decode("ascii")],
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0), env=system_env(), **_RUN,
    )
    out = (r.stdout or b"").decode("utf-8", "replace").strip().lstrip("﻿")
    return out or None


def _pick_linux(kind: str, default_dir: str) -> str | None:
    if kind == "folder":
        start = os.path.join(default_dir, "")
        candidates = [
            ["zenity", "--file-selection", "--directory", f"--filename={start}"],
            ["kdialog", "--getexistingdirectory", default_dir],
        ]
    else:
        start = os.path.join(default_dir, DEFAULT_WORKBOOK_NAME)
        candidates = [
            ["zenity", "--file-selection", "--save", "--confirm-overwrite", f"--filename={start}"],
            ["kdialog", "--getsavefilename", start, "*.xlsx"],
        ]
    for args in candidates:
        try:
            r = subprocess.run(args, text=True, env=system_env(), **_RUN)
        except FileNotFoundError:
            continue
        out = (r.stdout or "").strip()
        return out if r.returncode == 0 and out else None
    raise RuntimeError("No folder picker found (install zenity or kdialog) — type the path instead.")
