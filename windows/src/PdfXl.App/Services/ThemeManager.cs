using System.Windows;
using Microsoft.Win32;

namespace PdfXl.App.Services;

/// <summary>Light / Dark / System theme: swaps the colour dictionary that every view reads through DynamicResource.</summary>
public static class ThemeManager
{
    public static readonly string[] Order = ["system", "light", "dark"];

    private static string _preference = "system";
    private static bool _isDark;
    private static ResourceDictionary? _current;

    public static string Preference => _preference;
    public static bool IsDark => _isDark;

    public static event Action? Changed;

    public static void Apply(string preference)
    {
        _preference = Order.Contains(preference) ? preference : "system";
        _isDark = _preference == "dark" || (_preference == "system" && SystemPrefersDark());
        var dict = new ResourceDictionary { Source = new Uri($"pack://application:,,,/Themes/{(_isDark ? "Dark" : "Light")}.xaml") };
        var merged = Application.Current.Resources.MergedDictionaries;
        if (_current is not null) merged.Remove(_current);
        merged.Insert(0, dict);
        _current = dict;
        Changed?.Invoke();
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
