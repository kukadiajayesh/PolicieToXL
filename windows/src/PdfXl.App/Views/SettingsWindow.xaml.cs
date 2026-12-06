using System.Diagnostics;
using System.Windows;
using System.Windows.Input;
using System.Windows.Navigation;
using PdfXl.App.Services;
using PdfXl.App.ViewModels;

namespace PdfXl.App.Views;

public partial class SettingsWindow : Window
{
    private readonly MainViewModel _vm;
    private int _taps;
    private DateTime _lastTap;

    public SettingsWindow(MainViewModel vm)
    {
        InitializeComponent();
        WindowChromeHelper.Attach(this);
        _vm = vm;
        ConcurrencyBox.Text = vm.Services.Concurrency.ToString();
        Refresh();
        Loaded += (_, _) => { if (KeyEntry.Visibility == Visibility.Visible) KeyInput.Focus(); };
    }

    private void Refresh()
    {
        var info = _vm.Services.Config.GeminiKeyInfo();
        KeyCurrent.Visibility = info.KeySet ? Visibility.Visible : Visibility.Collapsed;
        NoKey.Visibility = info.KeySet ? Visibility.Collapsed : Visibility.Visible;
        KeyMasked.Text = info.Masked;
        var env = info.Source == "env";
        KeyEnvNote.Visibility = env ? Visibility.Visible : Visibility.Collapsed;
        RemoveButton.Visibility = env ? Visibility.Collapsed : Visibility.Visible;
        KeyEntry.Visibility = env ? Visibility.Collapsed : Visibility.Visible;
        // PasswordBox has no placeholder; the tooltip says what to paste.
        KeyInput.ToolTip = info.KeySet ? "Paste a new key to replace it" : "Paste Gemini API key";
        DevPanel.Visibility = _vm.DevOptions ? Visibility.Visible : Visibility.Collapsed;
        SaveButton.IsEnabled = KeyInput.Password.Trim().Length > 0;
    }

    private void ShowError(string? message)
    {
        KeyError.Text = message ?? "";
        KeyErrorRow.Visibility = string.IsNullOrEmpty(message) ? Visibility.Collapsed : Visibility.Visible;
    }

    private void OnKeyChanged(object sender, RoutedEventArgs e) => SaveButton.IsEnabled = KeyInput.Password.Trim().Length > 0;

    private void OnKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter && SaveButton.IsEnabled) OnSave(sender, e);
    }

    private async void OnSave(object sender, RoutedEventArgs e)
    {
        ShowError(null);
        SaveButton.IsEnabled = KeyInput.IsEnabled = false;
        SaveButton.Content = "Validating…";
        try
        {
            var status = await _vm.Services.Extraction.SaveKeyAsync(KeyInput.Password);
            if (!status.Ok)
            {
                ShowError(status.Error);
                return;
            }
            KeyInput.Clear();
            _vm.ApplyGeminiStatus(status);
            _vm.Flash("Gemini API key saved.");
            Refresh();
        }
        finally
        {
            SaveButton.Content = "Save";
            KeyInput.IsEnabled = true;
            SaveButton.IsEnabled = KeyInput.Password.Trim().Length > 0;
        }
    }

    private async void OnRemove(object sender, RoutedEventArgs e)
    {
        try
        {
            _vm.Services.Extraction.RemoveKey();
        }
        catch (Exception ex)
        {
            ShowError($"Could not update config: {ex.Message}");
            return;
        }
        Refresh();
        await _vm.CheckGeminiAsync(refresh: false);
    }

    /// <summary>Five quick taps on the title toggle developer options (as in the web UI).</summary>
    private void OnTitleTap(object sender, MouseButtonEventArgs e)
    {
        var now = DateTime.UtcNow;
        _taps = (now - _lastTap).TotalMilliseconds < 1500 ? _taps + 1 : 1;
        _lastTap = now;
        if (_taps < 5) return;
        _taps = 0;
        _vm.DevOptions = !_vm.DevOptions;
        _vm.Flash(_vm.DevOptions ? "Developer mode on." : "Developer mode off.");
        Refresh();
    }

    private void OnConcurrencyCommit(object sender, RoutedEventArgs e)
    {
        _vm.Services.Concurrency = int.TryParse(ConcurrencyBox.Text, out var n) ? n : 1;
        ConcurrencyBox.Text = _vm.Services.Concurrency.ToString();
    }

    protected override void OnClosed(EventArgs e)
    {
        if (DevPanel.Visibility == Visibility.Visible) OnConcurrencyCommit(this, new RoutedEventArgs());
        base.OnClosed(e);
    }

    private void OnLink(object sender, RequestNavigateEventArgs e)
    {
        Process.Start(new ProcessStartInfo(e.Uri.AbsoluteUri) { UseShellExecute = true })?.Dispose();
        e.Handled = true;
    }
}
