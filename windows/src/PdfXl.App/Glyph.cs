using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Documents;
using System.Windows.Media;
using Path = System.Windows.Shapes.Path;

namespace PdfXl.App;

/// <summary>
/// Flat line icons from the web UI (frontend/src/Icons.jsx, adapted from Lucide,
/// ISC licence): 24×24 path data drawn with the surrounding text colour.
/// </summary>
public sealed class Glyph : Viewbox
{
    private sealed record Shape(string Data, bool Filled);

    private static readonly Dictionary<string, Shape> Shapes = new()
    {
        ["x"] = new("M18 6 6 18M6 6l12 12", false),
        ["chevron-down"] = new("m6 9 6 6 6-6", false),
        ["chevron-up"] = new("m18 15-6-6-6 6", false),
        ["chevron-left"] = new("m15 18-6-6 6-6", false),
        ["chevron-right"] = new("m9 18 6-6-6-6", false),
        ["plus"] = new("M5 12h14M12 5v14", false),
        ["minus"] = new("M5 12h14", false),
        ["star"] = new("M12,2 L15.09,8.26 L22,9.27 L17,14.14 L18.18,21.02 L12,17.77 L5.82,21.02 L7,14.14 L2,9.27 L8.91,8.26 L12,2 Z", true),
        ["monitor"] = new("M4,3 H20 A2,2 0 0 1 22,5 V15 A2,2 0 0 1 20,17 H4 A2,2 0 0 1 2,15 V5 A2,2 0 0 1 4,3 Z M8 21h8M12 17v4", false),
        ["sun"] = new("M8,12 A4,4 0 1 0 16,12 A4,4 0 1 0 8,12 Z M12 2v2M12 20v2m-7.07-17.07 1.41 1.41m11.32 11.32 1.41 1.41M2 12h2m16 0h2M6.34 17.66l-1.41 1.41M19.07 4.93l-1.41 1.41", false),
        ["moon"] = new("M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9Z", false),
        ["history"] = new("M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8 M3 3v5h5M12 7v5l4 2", false),
        ["settings"] = new("M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z M9,12 A3,3 0 1 0 15,12 A3,3 0 1 0 9,12 Z", false),
        ["alert-circle"] = new("M2,12 A10,10 0 1 0 22,12 A10,10 0 1 0 2,12 Z M12 8v4M12 16h.01", false),
        ["cloud"] = new("M17.5 19H9a7 7 0 1 1 6.71-9h1.79a4.5 4.5 0 1 1 0 9Z", false),
        ["upload"] = new("M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4M17 8l-5-5-5 5M12 3v12", false),
        ["square-plus"] = new("M5,3 H19 A2,2 0 0 1 21,5 V19 A2,2 0 0 1 19,21 H5 A2,2 0 0 1 3,19 V5 A2,2 0 0 1 5,3 Z M8 12h8M12 8v8", false),
        ["folder"] = new("M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z", false),
        ["file"] = new("M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7Z M14 2v4a2 2 0 0 0 2 2h4M16 13H8M16 17H8M10 9H8", false),
        ["reset"] = new("M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8 M3 3v5h5", false),
        ["copy"] = new("M10,8 H20 A2,2 0 0 1 22,10 V20 A2,2 0 0 1 20,22 H10 A2,2 0 0 1 8,20 V10 A2,2 0 0 1 10,8 Z M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2", false),
        ["search"] = new("M3,11 A8,8 0 1 0 19,11 A8,8 0 1 0 3,11 Z M21 21l-4.3-4.3", false),
        ["grip"] = new("M7.4,5 A1.6,1.6 0 1 0 10.6,5 A1.6,1.6 0 1 0 7.4,5 Z M7.4,12 A1.6,1.6 0 1 0 10.6,12 A1.6,1.6 0 1 0 7.4,12 Z M7.4,19 A1.6,1.6 0 1 0 10.6,19 A1.6,1.6 0 1 0 7.4,19 Z M13.4,5 A1.6,1.6 0 1 0 16.6,5 A1.6,1.6 0 1 0 13.4,5 Z M13.4,12 A1.6,1.6 0 1 0 16.6,12 A1.6,1.6 0 1 0 13.4,12 Z M13.4,19 A1.6,1.6 0 1 0 16.6,19 A1.6,1.6 0 1 0 13.4,19 Z", true),
        ["gauge"] = new("m12 14 4-4 M3.34 19a10 10 0 1 1 17.32 0", false),
        ["play"] = new("M6,3 L20,12 L6,21 L6,3 Z", false),
        ["pause"] = new("M7,4 H9 A1,1 0 0 1 10,5 V19 A1,1 0 0 1 9,20 H7 A1,1 0 0 1 6,19 V5 A1,1 0 0 1 7,4 Z M15,4 H17 A1,1 0 0 1 18,5 V19 A1,1 0 0 1 17,20 H15 A1,1 0 0 1 14,19 V5 A1,1 0 0 1 15,4 Z", false),
        ["eye"] = new("M2.06 12.35a1 1 0 0 1 0-.7 10.75 10.75 0 0 1 19.88 0 1 1 0 0 1 0 .7 10.75 10.75 0 0 1-19.88 0 M9,12 A3,3 0 1 0 15,12 A3,3 0 1 0 9,12 Z", false),
        ["eye-off"] = new("M10.73 5.08a10.74 10.74 0 0 1 11.2 6.57 1 1 0 0 1 0 .7 10.75 10.75 0 0 1-1.44 2.49 M14.08 14.16a3 3 0 0 1-4.24-4.24 M17.48 17.5a10.75 10.75 0 0 1-15.42-5.15 1 1 0 0 1 0-.7 10.75 10.75 0 0 1 4.45-5.14 m2 2 20 20", false),
        ["check"] = new("M20 6 9 17l-5-5", false),
        ["external"] = new("M15 3h6v6M10 14 21 3M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6", false),
        ["power"] = new("M12 2v10 M18.4 6.6a9 9 0 1 1-12.77.04", false),
        ["dot"] = new("M7,12 A5,5 0 1 0 17,12 A5,5 0 1 0 7,12 Z", true),
        ["terminal"] = new("m4 17 6-6-6-6 M12 19h8", false),
        ["trash"] = new("M3 6h18 M19 6v14c0 1-1 2-2 2H7c-1 0-2-1-2-2V6 M8 6V4c0-1 1-2 2-2h4c1 0 2 1 2 2v2", false),
        ["info"] = new("M2,12 A10,10 0 1 0 22,12 A10,10 0 1 0 2,12 Z M12 16v-4 M12 8h.01", false),
        ["key"] = new("M2 18v3c0 .6.4 1 1 1h4v-3h3v-3h2l1.4-1.4a6.5 6.5 0 1 0-4-4Z M16.5 7.5h.01", false),
    };

    private static readonly Dictionary<string, Geometry?> Parsed = new();

    /// <summary>Icon colour; inherited from the surrounding text when not set.</summary>
    public static readonly DependencyProperty ForegroundProperty =
        TextElement.ForegroundProperty.AddOwner(typeof(Glyph));

    public Brush Foreground
    {
        get => (Brush)GetValue(ForegroundProperty);
        set => SetValue(ForegroundProperty, value);
    }

    public static readonly DependencyProperty KindProperty = DependencyProperty.Register(
        nameof(Kind), typeof(string), typeof(Glyph), new PropertyMetadata("", (d, _) => ((Glyph)d).Build()));

    public static readonly DependencyProperty SizeProperty = DependencyProperty.Register(
        nameof(Size), typeof(double), typeof(Glyph), new PropertyMetadata(14.0, (d, _) => ((Glyph)d).Build()));

    public string Kind
    {
        get => (string)GetValue(KindProperty);
        set => SetValue(KindProperty, value);
    }

    public double Size
    {
        get => (double)GetValue(SizeProperty);
        set => SetValue(SizeProperty, value);
    }

    public Glyph()
    {
        Stretch = Stretch.Uniform;
        VerticalAlignment = VerticalAlignment.Center;
        SnapsToDevicePixels = true;
        Build();
    }

    /// <summary>Parsed once per kind; a bad path yields an empty icon rather than a crash.</summary>
    private static Geometry? GeometryFor(string kind)
    {
        lock (Parsed)
        {
            if (Parsed.TryGetValue(kind, out var g)) return g;
            try
            {
                g = Shapes.TryGetValue(kind, out var s) ? Geometry.Parse(s.Data) : null;
                g?.Freeze();
            }
            catch (FormatException)
            {
                g = null;
            }
            Parsed[kind] = g;
            return g;
        }
    }

    private void Build()
    {
        Width = Height = Size;
        var canvas = new Canvas { Width = 24, Height = 24 };
        var geometry = GeometryFor(Kind ?? "");
        if (geometry is not null)
        {
            var path = new Path
            {
                Data = geometry,
                StrokeThickness = 2,
                StrokeLineJoin = PenLineJoin.Round,
                StrokeStartLineCap = PenLineCap.Round,
                StrokeEndLineCap = PenLineCap.Round,
            };
            // TextElement.Foreground is inherited, so icons follow the text colour (and theme).
            var fg = new Binding { Path = new PropertyPath(TextElement.ForegroundProperty), RelativeSource = RelativeSource.Self };
            if (Shapes[Kind ?? ""].Filled) path.SetBinding(Path.FillProperty, fg);
            else path.SetBinding(Path.StrokeProperty, fg);
            canvas.Children.Add(path);
        }
        Child = canvas;
    }
}
