using System.Diagnostics;
using System.Windows;
using System.Windows.Navigation;
using System.Windows.Threading;
using PdfXl.App.Services;
using PdfXl.App.ViewModels;
using PdfXl.Core.Usage;

namespace PdfXl.App.Views;

public partial class UsageWindow : Window
{
    private readonly MainViewModel _vm;
    private readonly DispatcherTimer _timer = new() { Interval = TimeSpan.FromSeconds(5) };

    public sealed record Line(string Name, bool Current, string Rpm, string Tpm, string Rpd, string Tpd, string Left, string LeftKind, string? LeftTip);

    public UsageWindow(MainViewModel vm)
    {
        InitializeComponent();
        WindowChromeHelper.Attach(this);
        _vm = vm;
        // Per-minute counts decay, so keep it live while open.
        _timer.Tick += (_, _) => Load();
        _timer.Start();
        Closed += (_, _) => _timer.Stop();
        Load();
    }

    private static string Cell(ModelUsage u, string k)
    {
        var used = u.Used.GetValueOrDefault(k);
        return u.Limits.TryGetValue(k, out var lim) && lim > 0 ? $"{used:N0} / {lim:N0}" : $"{used:N0}";
    }

    private void Load()
    {
        _vm.RefreshUsage();
        var snap = _vm.Usage;
        var current = _vm.SelectedModel?.Name;
        var names = _vm.Models.Select(m => m.Name).OrderBy(n => n == current ? 0 : 1).ToList();
        Table.ItemsSource = names.Select(n =>
        {
            var u = snap?.Models.GetValueOrDefault(n)
                    ?? new ModelUsage(new Dictionary<string, long> { ["rpm"] = 0, ["tpm"] = 0, ["rpd"] = 0, ["tpd"] = 0 }, new Dictionary<string, long>(), 0);
            string left, kind;
            string? tip = null;
            if (u.RetryIn > 0) { left = $"Blocked · retry in {u.RetryIn}s"; kind = "out"; }
            else if (u.Limits.TryGetValue("rpd", out var lim) && lim > 0)
            {
                var l = Math.Max(0, lim - u.Used["rpd"]);
                left = $"{l:N0} requests";
                kind = l == 0 ? "out" : (double)l / lim < 0.2 ? "low" : "";
            }
            else { left = "Unknown"; kind = "unknown"; tip = "Not known until Google reports this model's daily limit"; }
            return new Line(n, n == current, Cell(u, "rpm"), Cell(u, "tpm"), Cell(u, "rpd"), Cell(u, "tpd"), left, kind, tip);
        }).ToList();
    }

    private void OnLink(object sender, RequestNavigateEventArgs e)
    {
        Process.Start(new ProcessStartInfo(e.Uri.AbsoluteUri) { UseShellExecute = true })?.Dispose();
        e.Handled = true;
    }
}
