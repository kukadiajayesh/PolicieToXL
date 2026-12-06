using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media.Imaging;
using CommunityToolkit.Mvvm.ComponentModel;
using PdfXl.App.Services;
using PdfXl.App.ViewModels;
using PdfXl.Core;
using PdfXl.Core.Formatting;
using PdfXl.Core.Preview;

namespace PdfXl.App.Views;

/// <summary>
/// Full-page PDF view with every extracted field boxed, beside an editable field
/// list. Select a field to highlight it and jump to its page; Submit applies the
/// edits. ← → step through the tab's rows (keeping edits), Esc closes.
/// Port of the web UI's verify modal.
/// </summary>
public partial class VerifyWindow : Window
{
    public sealed partial class FieldVm(string column, string value) : ObservableObject
    {
        public string Column { get; } = column;

        [ObservableProperty] private string _value = value;
        [ObservableProperty] private bool _selected;

        partial void OnValueChanged(string value)
        {
            // Policy numbers are kept space-free, as in the grid.
            if (Column == "Policy No.")
            {
                var clean = CellFormat.FormatPolicyNo(value);
                if (clean != value) Value = clean;
            }
        }
    }

    private const double ZoomMin = 1, ZoomMax = 3, ZoomStep = 0.25;

    private readonly MainViewModel _vm;
    private readonly List<RowVm> _rows;
    private RowVm _row;
    private List<FieldVm> _fields = [];
    private List<int> _pages = [];
    private readonly Dictionary<int, Image> _pageImages = [];
    private double _zoom = 1;
    private string? _selected;
    private int _renderGen;

    public VerifyWindow(MainViewModel vm, RowVm row)
    {
        InitializeComponent();
        WindowChromeHelper.Attach(this);
        _vm = vm;
        _rows = vm.PreviewableRows();
        _row = row;
        PreviewKeyDown += OnKey;
        Loaded += (_, _) => Open(row);
    }

    private int Position => _rows.IndexOf(_row);

    private void Open(RowVm row)
    {
        _row = row;
        _selected = null;
        var cols = _vm.CurrentColumns.Where(c => c != Fields.SourceFile);
        _fields = cols.Select(c => new FieldVm(c, c == "Policy No." ? CellFormat.FormatPolicyNo(row.Cell(c).Raw) : row.Cell(c).Raw)).ToList();
        FieldList.ItemsSource = _fields;
        TitleText.Text = $"Verify — {row.SourceFile}";
        Title = TitleText.Text;
        CountText.Text = $"{Position + 1} / {_rows.Count}";
        PrevButton.IsEnabled = Position > 0;
        NextButton.IsEnabled = Position >= 0 && Position < _rows.Count - 1;

        _pages = row.Row.Locations.Values.Select(l => l.Page).Distinct().Order().ToList();
        if (_pages.Count == 0) _pages = [0]; // nothing located: still show the first page
        Pages.Children.Clear();
        _pageImages.Clear();
        foreach (var p in _pages)
        {
            var img = new Image { Margin = new Thickness(0, 0, 0, 12), Stretch = System.Windows.Media.Stretch.Uniform };
            RenderOptionsHighQuality(img);
            _pageImages[p] = img;
            Pages.Children.Add(img);
        }
        PageScroll.ScrollToHome();
        PageScroll.ScrollToLeftEnd();
        ApplyZoom();
        _ = RenderPagesAsync();
    }

    private static void RenderOptionsHighQuality(Image img) =>
        System.Windows.Media.RenderOptions.SetBitmapScalingMode(img, System.Windows.Media.BitmapScalingMode.HighQuality);

    /// <summary>Render every located page with all boxes, the selected field in red.</summary>
    private async Task RenderPagesAsync()
    {
        var gen = ++_renderGen;
        var path = _row.Row.SourcePath;
        if (path is null) return;
        var boxes = _row.Row.Locations.ToList();
        var selected = _selected;
        PagesStatus.Text = _pageImages.Values.All(i => i.Source is null) ? "Loading…" : "";
        try
        {
            foreach (var p in _pages)
            {
                var hl = boxes.Where(kv => kv.Value.Page == p)
                    .Select(kv => new HighlightBox(kv.Key, kv.Value.Bbox[0], kv.Value.Bbox[1], kv.Value.Bbox[2], kv.Value.Bbox[3])).ToList();
                var png = await Task.Run(() => DocPreview.RenderPageWithHighlights(path, p, hl, selected));
                if (gen != _renderGen) return; // superseded (new selection or record)
                _pageImages[p].Source = MainWindow.ToBitmap(png);
            }
            PagesStatus.Text = "";
            ApplyZoom();
        }
        catch (Exception e)
        {
            if (gen != _renderGen) return;
            PagesStatus.Text = e is FileNotFoundException ? "The PDF has moved or been deleted." : $"Could not render the PDF: {e.Message}";
        }
    }

    // ── fields ───────────────────────────────────────────────────────────────
    private void OnFieldFocus(object sender, KeyboardFocusChangedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is not FieldVm f || _selected == f.Column) return;
        _selected = f.Column;
        foreach (var x in _fields) x.Selected = x == f;
        if (_row.Row.Locations.TryGetValue(f.Column, out var loc) && _pageImages.TryGetValue(loc.Page, out var img))
            img.BringIntoView();
        _ = RenderPagesAsync();
    }

    private Dictionary<string, string> Edits() => _fields.ToDictionary(f => f.Column, f => f.Value);

    private void ApplyEdits() => _vm.ApplyEdits(_row, Edits());

    private void OnSubmit(object sender, RoutedEventArgs e)
    {
        ApplyEdits();
        _vm.Flash("Row updated.");
        Close();
    }

    // ── navigation ───────────────────────────────────────────────────────────
    private void Step(int dir)
    {
        var i = Position + dir;
        if (Position < 0 || i < 0 || i >= _rows.Count) return;
        ApplyEdits(); // keep edits made on this record
        Open(_rows[i]);
    }

    private void OnPrev(object sender, RoutedEventArgs e) => Step(-1);
    private void OnNext(object sender, RoutedEventArgs e) => Step(1);

    private void OnKey(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape) { Close(); e.Handled = true; return; }
        if (Keyboard.FocusedElement is TextBox) return; // arrows move the caret while typing
        if (e.Key == Key.Left) { Step(-1); e.Handled = true; }
        else if (e.Key == Key.Right) { Step(1); e.Handled = true; }
    }

    // ── zoom ─────────────────────────────────────────────────────────────────
    private void SetZoom(double z)
    {
        _zoom = Math.Round(Math.Clamp(z, ZoomMin, ZoomMax), 2);
        ApplyZoom();
    }

    /// <summary>100% = page fits the viewer's width; zoom scales from there.</summary>
    private void ApplyZoom()
    {
        var fit = Math.Max(200, PageScroll.ViewportWidth - 24);
        foreach (var img in _pageImages.Values)
        {
            var natural = img.Source is BitmapSource b ? b.PixelWidth : fit;
            img.Width = _zoom > 1 ? fit * _zoom : Math.Min(fit, natural);
        }
        ZoomText.Content = $"{Math.Round(_zoom * 100)}%";
        ZoomOutButton.IsEnabled = _zoom > ZoomMin;
        ZoomInButton.IsEnabled = _zoom < ZoomMax;
    }

    private void OnZoomIn(object sender, RoutedEventArgs e) => SetZoom(_zoom + ZoomStep);
    private void OnZoomOut(object sender, RoutedEventArgs e) => SetZoom(_zoom - ZoomStep);
    private void OnZoomReset(object sender, RoutedEventArgs e) => SetZoom(1);
    private void OnViewerSizeChanged(object sender, SizeChangedEventArgs e) => ApplyZoom();

    private void OnWheel(object sender, MouseWheelEventArgs e)
    {
        if ((Keyboard.Modifiers & ModifierKeys.Control) == 0) return;
        SetZoom(_zoom + (e.Delta > 0 ? ZoomStep : -ZoomStep));
        e.Handled = true;
    }

    // ── drag to pan ──────────────────────────────────────────────────────────
    private Point? _panStart;
    private double _panH, _panV;

    private void OnPanStart(object sender, MouseButtonEventArgs e)
    {
        // Leave the scrollbars alone.
        if (e.OriginalSource is DependencyObject d && MainWindow.FindAncestor<System.Windows.Controls.Primitives.ScrollBar>(d) is not null) return;
        _panStart = e.GetPosition(PageScroll);
        _panH = PageScroll.HorizontalOffset;
        _panV = PageScroll.VerticalOffset;
        PageScroll.CaptureMouse();
        e.Handled = true;
    }

    private void OnPanMove(object sender, MouseEventArgs e)
    {
        if (_panStart is not { } s) return;
        var p = e.GetPosition(PageScroll);
        PageScroll.ScrollToHorizontalOffset(_panH - (p.X - s.X));
        PageScroll.ScrollToVerticalOffset(_panV - (p.Y - s.Y));
    }

    private void OnPanEnd(object sender, MouseButtonEventArgs e)
    {
        if (_panStart is null) return;
        _panStart = null;
        PageScroll.ReleaseMouseCapture();
    }
}
