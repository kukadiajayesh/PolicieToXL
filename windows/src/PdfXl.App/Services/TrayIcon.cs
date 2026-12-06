using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using PdfXl.Core.Watch;

namespace PdfXl.App.Services;

/// <summary>
/// Notification-area icon (port of tray.py): status line, Open, Start/Stop
/// watching, Open watch folder, Quit — and desktop notifications for the
/// folder watcher. The icon gets a status dot: green = watching, amber = busy/paused.
/// </summary>
public sealed class TrayIcon : IDisposable
{
    public const string AppName = "Insurance Policy Extractor";

    private readonly NotifyIcon _icon;
    private readonly FolderWatcher _watcher;
    private readonly Icon _baseIcon;
    private readonly ToolStripMenuItem _status, _toggle, _openFolder;
    private readonly System.Windows.Threading.DispatcherTimer _timer;
    private Icon? _stateIcon;
    private string? _lastState;

    public TrayIcon(FolderWatcher watcher, Action open, Action quit)
    {
        _watcher = watcher;
        _baseIcon = (Environment.ProcessPath is { } exe ? Icon.ExtractAssociatedIcon(exe) : null) ?? SystemIcons.Application;

        _status = new ToolStripMenuItem(AppName) { Enabled = false };
        var openItem = new ToolStripMenuItem($"Open {AppName}", null, (_, _) => open()) { Font = new Font(SystemFonts.MenuFont ?? Control.DefaultFont, System.Drawing.FontStyle.Bold) };
        _toggle = new ToolStripMenuItem("Start watching", null, (_, _) => Toggle());
        _openFolder = new ToolStripMenuItem("Open watch folder", null, (_, _) => OpenFolder());
        var menu = new ContextMenuStrip();
        menu.Items.AddRange([_status, new ToolStripSeparator(), openItem, _toggle, _openFolder, new ToolStripSeparator(),
                             new ToolStripMenuItem("Quit", null, (_, _) => quit())]);
        menu.Opening += (_, _) => Refresh(force: true);

        _icon = new NotifyIcon { Icon = _baseIcon, Text = AppName, ContextMenuStrip = menu, Visible = true };
        _icon.MouseClick += (_, e) => { if (e.Button == MouseButtons.Left) open(); };

        _timer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(1.5) };
        _timer.Tick += (_, _) => Refresh();
        _timer.Start();
        Refresh(force: true);
    }

    /// <summary>Best-effort desktop notification (a toast on Windows 10/11).</summary>
    public void Notify(string title, string message)
    {
        try { _icon.ShowBalloonTip(5000, title, message, ToolTipIcon.None); }
        catch (Exception) { /* never break the watcher over a notification */ }
    }

    private (string State, string Text) State()
    {
        var s = _watcher.Status();
        if (!s.Settings.Enabled) return ("idle", s.Settings.Folder.Length > 0 ? "Ready" : "Ready · no watch folder set");
        if (s.Current is not null)
            return ("busy", $"Extracting {s.Current}" + (s.Queued > 1 ? $" (+{s.Queued - 1} queued)" : ""));
        if (s.PausedFor > 0) return ("busy", $"Rate-limited · resuming in {s.PausedFor}s");
        return ("watching", "Watching for new PDFs");
    }

    private void Toggle()
    {
        var s = _watcher.Settings();
        if (s.Enabled) _watcher.Configure(enabled: false);
        else if (s.Folder.Length > 0) _watcher.Configure(enabled: true);
        Refresh(force: true);
    }

    private void OpenFolder()
    {
        var folder = FolderWatcher.ExpandUser(_watcher.Settings().Folder);
        if (Directory.Exists(folder)) Shell.Open(folder);
    }

    private void Refresh(bool force = false)
    {
        try
        {
            var (state, text) = State();
            var settings = _watcher.Settings();
            _status.Text = $"{AppName} — {text}";
            _toggle.Text = settings.Enabled ? "Stop watching" : "Start watching";
            _toggle.Enabled = _openFolder.Enabled = settings.Folder.Length > 0;
            var tip = $"{AppName} — {text}";
            _icon.Text = tip.Length > 127 ? tip[..127] : tip;
            if (force || state != _lastState)
            {
                var old = _stateIcon;
                _stateIcon = Draw(state);
                _icon.Icon = _stateIcon ?? _baseIcon;
                DestroyIcon(old);
                _lastState = state;
            }
        }
        catch (Exception) { /* status display only */ }
    }

    /// <summary>The app icon with a status dot in the corner (none when idle).</summary>
    private Icon? Draw(string state)
    {
        Color? colour = state switch
        {
            "watching" => Color.FromArgb(47, 207, 143),
            "busy" => Color.FromArgb(242, 177, 60),
            _ => null,
        };
        if (colour is null) return null;
        const int n = 32;
        using var bmp = new Bitmap(n, n);
        using (var g = Graphics.FromImage(bmp))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (var src = new Icon(_baseIcon, n, n)) g.DrawIcon(src, new Rectangle(0, 0, n, n));
            g.FillEllipse(Brushes.White, 18, 18, 14, 14);
            using var b = new SolidBrush(colour.Value);
            g.FillEllipse(b, 20, 20, 10, 10);
        }
        return Icon.FromHandle(bmp.GetHicon());
    }

    [DllImport("user32.dll")]
    private static extern bool DestroyIcon(IntPtr handle);

    private static void DestroyIcon(Icon? icon)
    {
        if (icon is null) return;
        DestroyIcon(icon.Handle);
        icon.Dispose();
    }

    public void Dispose()
    {
        _timer.Stop();
        _icon.Visible = false;
        _icon.Dispose();
        DestroyIcon(_stateIcon);
    }
}
