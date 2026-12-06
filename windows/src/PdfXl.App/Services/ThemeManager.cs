using System.Windows;
using System.Windows.Media;
using Microsoft.Win32;

namespace PdfXl.App.Services;

/// <summary>Light / Dark / System theme: swaps the colour dictionary that every view reads through DynamicResource.</summary>
public static class ThemeManager
{
    public static readonly string[] Order = ["system", "light", "dark"];

    public static readonly string[] Accents = ["blue", "green", "violet"];

    private static string _accent = "blue";
    private static string _preference = "system";
    private static bool _isDark;
    private static ResourceDictionary? _current;

    public static string Preference => _preference;
    public static bool IsDark => _isDark;
    public static string Accent => _accent;

    /// <summary>Choose the accent colour family and re-apply the current theme.</summary>
    public static void SetAccent(string accent)
    {
        _accent = Accents.Contains(accent) ? accent : "blue";
        if (_current is not null) Apply(_preference);
    }

    public static event Action? Changed;

    public static void Apply(string preference)
    {
        _preference = Order.Contains(preference) ? preference : "system";
        _isDark = _preference == "dark" || (_preference == "system" && SystemPrefersDark());
        var dict = new ResourceDictionary { Source = new Uri($"pack://application:,,,/Themes/{(_isDark ? "Dark" : "Light")}.xaml") };
        ApplyAccent(dict);
        var merged = Application.Current.Resources.MergedDictionaries;
        if (_current is not null) merged.Remove(_current);
        merged.Insert(0, dict);
        _current = dict;
        Changed?.Invoke();
    }

    private static void ApplyAccent(ResourceDictionary dict)
    {
        if (_accent == "blue") return; // the theme files already carry the Windows blue
        var (hex, onHex) = (_accent, _isDark) switch
        {
            ("green", true) => ("#5FD38D", "#000000"),
            ("violet", true) => ("#C8A8FF", "#000000"),
            ("green", false) => ("#107C41", "#FFFFFF"),
            _ => ("#6534C9", "#FFFFFF"),
        };
        var c = (Color)ColorConverter.ConvertFromString(hex);
        Color Shift(double f) => Color.FromRgb(
            (byte)Math.Clamp(c.R * f, 0, 255), (byte)Math.Clamp(c.G * f, 0, 255), (byte)Math.Clamp(c.B * f, 0, 255));
        Color Alpha(byte a) => Color.FromArgb(a, c.R, c.G, c.B);
        double hover = _isDark ? 0.92 : 1.12, press = _isDark ? 0.84 : 0.9;
        byte soft = _isDark ? (byte)0x24 : (byte)0x17;
        void Set(string key, Color color) => dict[key] = new SolidColorBrush(color);
        Set("Accent", c); Set("Brand", c);
        Set("AccentHover", Shift(hover)); Set("AccentPressed", Shift(press));
        Set("AccentSoft", Alpha(soft)); Set("BrandSoft", Alpha(soft));
        Set("CellFocus", Alpha(_isDark ? (byte)0x26 : (byte)0x1F));
        Set("OnAccent", (Color)ColorConverter.ConvertFromString(onHex));
    }

    public static string Next(string preference) => Order[(Array.IndexOf(Order, preference) + 1) % Order.Length];

    /// <summary>Follow Windows' app colour setting while the preference is "system".</summary>
    public static void WatchSystem()
    {
        SystemEvents.UserPreferenceChanged += (_, e) =>
        {
            if (e.Category == UserPreferenceCategory.General && _preference == "system")
                Application.Current.Dispatcher.BeginInvoke(() => Apply("system"));
        };
    }

    public static bool SystemPrefersDark()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            return key?.GetValue("AppsUseLightTheme") is int v && v == 0;
        }
        catch (Exception)
        {
            return false;
        }
    }
}
