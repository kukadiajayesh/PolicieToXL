using System.Windows;
using System.Windows.Threading;
using PdfXl.App.Services;
using PdfXl.App.ViewModels;
using PdfXl.App.Views;
using PdfXl.Core;
using PdfXl.Core.Logging;

namespace PdfXl.App;

/// <summary>
/// Startup and shutdown: one running copy, the shared services, the window and
/// the notification-area icon. Quitting flushes the folder watcher.
///
/// Flags: --minimized starts hidden in the notification area (if watching);
/// --smoke-test builds every window then exits 0 (CI check that the XAML loads).
/// </summary>
public partial class App : Application
{
    private SingleInstance? _instance;
    private AppServices? _services;
    private TrayIcon? _tray;
    private MainWindow? _window;
    private bool _quitting;
    private bool _toldAboutTray;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        var args = e.Args.Select(a => a.ToLowerInvariant()).ToHashSet();
        var smoke = args.Contains("--smoke-test");

        DispatcherUnhandledException += OnUnhandled;
        AppDomain.CurrentDomain.UnhandledException += (_, ev) => WriteCrash(ev.ExceptionObject as Exception);
        TaskScheduler.UnobservedTaskException += (_, ev) => { Log.Error("app", ev.Exception.GetBaseException().Message); ev.SetObserved(); };

        if (!smoke)
        {
            _instance = new SingleInstance("InsurancePolicyExtractor", () => Dispatcher.BeginInvoke(ShowWindow));
            if (!_instance.IsFirst)
            {
                _instance.SignalFirst(); // bring the running copy to the front
                _instance.Dispose();
                Shutdown(0);
                return;
            }
        }

        _services = new AppServices();
        WindowChromeHelper.SetBackdrop(_services.Backdrop);
        ThemeManager.SetAccent(_services.Accent);
        ThemeManager.Apply(_services.Theme);
        ThemeManager.WatchSystem();

        var vm = new MainViewModel(_services);
        vm.QuitRequested += Quit;
        _window = new MainWindow(vm);
        _window.Closed += (_, _) => Quit();
        _window.HiddenToTray += () =>
        {
            if (_toldAboutTray) return;
            _toldAboutTray = true;
            _tray?.Notify(TrayIcon.AppName, "Still watching the folder. Open or quit it from the icon in the notification area.");
        };

        if (smoke)
        {
            RunSmokeTest(vm);
            return;
        }

        _tray = new TrayIcon(_services.Watcher, ShowWindow, Quit);
        // The watcher reports from its worker thread; NotifyIcon belongs to the UI thread.
        _services.Notify = (title, message) => Dispatcher.BeginInvoke(() => _tray?.Notify(title, message));
        _services.Watcher.Start();

        if (args.Contains("--minimized") && vm.Watch.Enabled) _toldAboutTray = true;
        else _window.Show();

        _ = vm.CheckGeminiAsync(refresh: false);
    }

    private void ShowWindow()
    {
        if (_window is null || _quitting) return;
        if (!_window.IsVisible) _window.Show();
        if (_window.WindowState == WindowState.Minimized) _window.WindowState = WindowState.Normal;
        _window.Activate();
        // Activate alone doesn't always win focus from another app.
        _window.Topmost = true;
        _window.Topmost = false;
        _window.Focus();
    }

    private void Quit()
    {
        if (_quitting) return;
        _quitting = true;
        if (_window is not null)
        {
            _window.AllowClose = true;
            if (_window.IsLoaded) _window.Close();
        }
        _tray?.Dispose();
        try { _services?.Dispose(); }
        catch (Exception ex) { Log.Error("app", $"Shutdown: {ex.Message}"); }
        _instance?.Dispose();
        Shutdown(0);
    }

    /// <summary>Open every window once, then quit: proves the XAML and resources load on a real Windows box.</summary>
    private async void RunSmokeTest(MainViewModel vm)
    {
        try
        {
            _window!.Show();
            await Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            var origTheme = vm.Theme;
            var origBackdrop = vm.Backdrop;
            foreach (var theme in ThemeManager.Order) vm.Theme = theme;
            foreach (var backdrop in WindowChromeHelper.BackdropOrder) vm.Backdrop = backdrop;
            vm.Theme = origTheme;
            vm.Backdrop = origBackdrop;
            foreach (var nav in new[] { "extract", "watch", "history", "usage", "settings", "logs" })
            {
                vm.NavigateCommand.Execute(nav);
                await Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            }
            foreach (var w in new Window[] { new SettingsWindow(vm), new HistoryWindow(vm), new UsageWindow(vm) })
            {
                w.Owner = _window;
                w.Show();
                await Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                w.Close();
            }
            _quitting = true;
            _window.AllowClose = true;
            _window.Close();
            _services?.Dispose();
            Shutdown(0);
        }
        catch (Exception ex)
        {
            WriteCrash(ex);
            Shutdown(1);
        }
    }

    // ── crashes ──────────────────────────────────────────────────────────────
    private void OnUnhandled(object sender, DispatcherUnhandledExceptionEventArgs e)
    {
        WriteCrash(e.Exception);
        if (_window is null || !_window.IsLoaded)
        {
            // Startup failed: nothing to keep running.
            MessageBox.Show($"Insurance Policy Extractor could not start:\n\n{e.Exception.Message}\n\nDetails: {CrashFile}",
                TrayIcon.AppName, MessageBoxButton.OK, MessageBoxImage.Error);
            // Remove the notification-area icon now, or it lingers until hovered.
            _tray?.Dispose();
            _tray = null;
            _instance?.Dispose();
            _instance = null;
            Shutdown(1);
        }
        else
        {
            // Keep the app (and the watcher) alive; report the error in the window.
            Log.Error("app", e.Exception.Message);
            if (_window.DataContext is MainViewModel vm) vm.Flash($"Something went wrong: {e.Exception.Message}", "error");
        }
        e.Handled = true;
    }

    private static string CrashFile => Path.Combine(AppPaths.DataDir, "crash.log");

    private static void WriteCrash(Exception? ex)
    {
        if (ex is null) return;
        try
        {
            Directory.CreateDirectory(AppPaths.DataDir);
            File.AppendAllText(CrashFile, $"[{DateTime.Now:O}] {ex}\n\n");
        }
        catch (Exception) { /* nowhere left to report it */ }
    }
}
