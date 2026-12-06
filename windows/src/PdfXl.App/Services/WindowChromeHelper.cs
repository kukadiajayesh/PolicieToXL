using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;

namespace PdfXl.App.Services;

/// <summary>
/// Applies native Windows 11 DWM glass/backdrop effects (Mica, Mica Alt, Acrylic)
/// and immersive dark/light title bar chrome to WPF windows, with graceful fallback
/// to solid Fluent surfaces on Windows 10 or when Solid mode is selected.
/// </summary>
public static class WindowChromeHelper
{
    public static readonly string[] BackdropOrder = ["mica", "mica_alt", "acrylic", "solid"];

    private static string _backdrop = "mica";

    public static string Backdrop => _backdrop;
    public static bool SupportsSystemBackdrop => Environment.OSVersion.Version.Build >= 22000;
    public static bool SupportsBackdropTypes => Environment.OSVersion.Version.Build >= 22621;

    public static event Action? BackdropChanged;

    private const int DwmwaUseImmersiveDarkModeBefore20H1 = 19;
    private const int DwmwaUseImmersiveDarkMode = 20;
    private const int DwmwaCaptionColor = 35;
    private const int DwmwaTextColor = 36;
    private const int DwmwaSystemBackdropType = 38;
    private const int DwmwaMicaEffectLegacy = 1029;
    private const uint DwmwaColorDefault = 0xFFFFFFFF;

    // DWM_SYSTEMBACKDROP_TYPE
    private const int DwmsbtDisable = 1;         // None (solid)
    private const int DwmsbtMainWindow = 2;      // Mica
    private const int DwmsbtTransientWindow = 3; // Desktop Acrylic
    private const int DwmsbtTabbedWindow = 4;    // Mica Alt

    [StructLayout(LayoutKind.Sequential)]
    private struct Margins
    {
        public int Left, Right, Top, Bottom;
    }

    [DllImport("dwmapi.dll", PreserveSig = true)]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

    [DllImport("dwmapi.dll", PreserveSig = true)]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref uint attrValue, int attrSize);

    [DllImport("dwmapi.dll", PreserveSig = true)]
    private static extern int DwmExtendFrameIntoClientArea(IntPtr hwnd, ref Margins pMarInset);

    public static void SetBackdrop(string mode)
    {
        _backdrop = BackdropOrder.Contains(mode) ? mode : "mica";
        BackdropChanged?.Invoke();
    }

    /// <summary>Attach native Windows 11 glass backdrop and theme synchronization to a WPF window.</summary>
    public static void Attach(Window window)
    {
        void Apply() => ApplyToWindow(window);

        if (window.IsLoaded)
            Apply();
        else
            window.SourceInitialized += (_, _) => Apply();

        ThemeManager.Changed += Apply;
        BackdropChanged += Apply;
        window.Closed += (_, _) =>
        {
            ThemeManager.Changed -= Apply;
            BackdropChanged -= Apply;
        };
    }

    public static void ApplyToWindow(Window window)
    {
        var hwnd = new WindowInteropHelper(window).Handle;
        if (hwnd == IntPtr.Zero) return;

        int useDark = ThemeManager.IsDark ? 1 : 0;
        if (DwmSetWindowAttribute(hwnd, DwmwaUseImmersiveDarkMode, ref useDark, sizeof(int)) != 0)
            DwmSetWindowAttribute(hwnd, DwmwaUseImmersiveDarkModeBefore20H1, ref useDark, sizeof(int));

        bool useGlass = SupportsSystemBackdrop && _backdrop != "solid";

        if (useGlass)
        {
            // Clear any solid caption color override so the DWM glass material fills the title bar too.
            uint defaultColor = DwmwaColorDefault;
            DwmSetWindowAttribute(hwnd, DwmwaCaptionColor, ref defaultColor, sizeof(uint));
            DwmSetWindowAttribute(hwnd, DwmwaTextColor, ref defaultColor, sizeof(uint));

            // Make the WPF host transparent so the native DWM glass sheet shines through.
            if (HwndSource.FromHwnd(hwnd)?.CompositionTarget is { } target)
                target.BackgroundColor = Colors.Transparent;
            window.Background = Brushes.Transparent;

            var margins = new Margins { Left = -1, Right = -1, Top = -1, Bottom = -1 };
            DwmExtendFrameIntoClientArea(hwnd, ref margins);

            if (SupportsBackdropTypes)
            {
                int type = _backdrop switch
                {
                    "acrylic" => DwmsbtTransientWindow,
                    "mica_alt" => DwmsbtTabbedWindow,
                    _ => DwmsbtMainWindow,
                };
                DwmSetWindowAttribute(hwnd, DwmwaSystemBackdropType, ref type, sizeof(int));
            }
            else
            {
                // Windows 11 21H2 (build 22000) supports legacy Mica attribute 1029.
                int enable = 1;
                DwmSetWindowAttribute(hwnd, DwmwaMicaEffectLegacy, ref enable, sizeof(int));
            }
        }
        else
        {
            // Solid fallback (Windows 10 or user selected "Solid").
            if (SupportsBackdropTypes)
            {
                int none = DwmsbtDisable;
                DwmSetWindowAttribute(hwnd, DwmwaSystemBackdropType, ref none, sizeof(int));
            }
            else if (SupportsSystemBackdrop)
            {
                int disable = 0;
                DwmSetWindowAttribute(hwnd, DwmwaMicaEffectLegacy, ref disable, sizeof(int));
            }

            var margins = new Margins { Left = 0, Right = 0, Top = 0, Bottom = 0 };
            DwmExtendFrameIntoClientArea(hwnd, ref margins);

            var bg = ThemeManager.IsDark ? Color.FromRgb(0x20, 0x20, 0x20) : Color.FromRgb(0xF3, 0xF3, 0xF3);
            var fg = ThemeManager.IsDark ? Color.FromRgb(0xFF, 0xFF, 0xFF) : Color.FromRgb(0x1A, 0x1A, 0x1A);
            if (HwndSource.FromHwnd(hwnd)?.CompositionTarget is { } target)
                target.BackgroundColor = bg;
            window.SetResourceReference(Window.BackgroundProperty, "Bg");

            if (SupportsSystemBackdrop)
            {
                int captionColorRef = bg.R | (bg.G << 8) | (bg.B << 16);
                int textColorRef = fg.R | (fg.G << 8) | (fg.B << 16);
                DwmSetWindowAttribute(hwnd, DwmwaCaptionColor, ref captionColorRef, sizeof(int));
                DwmSetWindowAttribute(hwnd, DwmwaTextColor, ref textColorRef, sizeof(int));
            }
        }
    }
}
