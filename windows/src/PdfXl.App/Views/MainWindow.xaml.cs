using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Markup;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using PdfXl.App.ViewModels;
using PdfXl.Core;
using PdfXl.Core.Preview;

namespace PdfXl.App.Views;

public partial class MainWindow : Window
{
    private readonly MainViewModel _vm;
    private bool _rebuildingColumns;

    /// <summary>False while quitting for real; otherwise closing may just hide to the tray.</summary>
    public bool AllowClose { get; set; }

    /// <summary>Raised when the window hides to the tray instead of closing.</summary>
    public event Action? HiddenToTray;

    public MainWindow(MainViewModel vm)
    {
        InitializeComponent();
        _vm = vm;
        DataContext = vm;
        vm.ColumnsChanged += BuildColumns;
        vm.Logs.CollectionChanged += (_, _) =>
        {
            if (LogList.Items.Count > 0) LogList.ScrollIntoView(LogList.Items[^1]);
        };
        _hoverTimer.Tick += (_, _) => { _hoverTimer.Stop(); ShowPreview(); };
        BuildColumns();
    }

    // ── closing ──────────────────────────────────────────────────────────────
    protected override void OnClosing(CancelEventArgs e)
    {
        // While the folder watcher is on, closing the window keeps it running in the
        // notification area (as closing the browser tab used to keep the server up).
        if (!AllowClose && _vm.Watch.Enabled)
        {
            e.Cancel = true;
            Hide();
            HiddenToTray?.Invoke();
            return;
        }
        base.OnClosing(e);
    }

    // ── dialogs ──────────────────────────────────────────────────────────────
    private void OnOpenSettings(object sender, RoutedEventArgs e) => new SettingsWindow(_vm) { Owner = this }.ShowDialog();
    private void OnOpenHistory(object sender, RoutedEventArgs e) => new HistoryWindow(_vm) { Owner = this }.ShowDialog();
    private void OnOpenUsage(object sender, RoutedEventArgs e) => new UsageWindow(_vm) { Owner = this }.ShowDialog();

    private void OnPreviewRow(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.DataContext is RowVm row) OpenVerify(row);
    }

    private void OpenVerify(RowVm row)
    {
        HidePreview();
        new VerifyWindow(_vm, row) { Owner = this }.ShowDialog();
    }

    // ── drop zone ────────────────────────────────────────────────────────────
    private void OnDragOver(object sender, DragEventArgs e)
    {
        var ok = e.Data.GetDataPresent(DataFormats.FileDrop) && _vm.CanAddFiles;
        e.Effects = ok ? DragDropEffects.Copy : DragDropEffects.None;
        _vm.Dragging = ok;
        e.Handled = true;
    }

    private void OnDragLeave(object sender, DragEventArgs e) => _vm.Dragging = false;

    private void OnDrop(object sender, DragEventArgs e)
    {
        _vm.Dragging = false;
        if (e.Data.GetData(DataFormats.FileDrop) is string[] paths) _vm.AddPaths(paths);
    }

    private void OnDropZoneClick(object sender, MouseButtonEventArgs e)
    {
        // Clicks on the buttons inside the zone are theirs, not "pick files".
        if (e.OriginalSource is DependencyObject d && FindAncestor<ButtonBase>(d) is not null) return;
        if (_vm.CanAddFiles) _vm.PickFilesCommand.Execute(null);
    }

    private void OnPickFolder(object sender, RoutedEventArgs e) => _vm.PickFolderCommand.Execute(null);

    // ── watch inputs: commit on Enter or when focus leaves ──────────────────
    private void OnWatchFolderCommit(object sender, RoutedEventArgs e) => _vm.Watch.CommitFolderCommand.Execute(null);
    private void OnWatchExcelCommit(object sender, RoutedEventArgs e) => _vm.Watch.CommitExcelCommand.Execute(null);

    private void OnWatchBoxKey(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter) return;
        if (sender == WatchFolderBox) _vm.Watch.CommitFolderCommand.Execute(null);
        else _vm.Watch.CommitExcelCommand.Execute(null);
        Keyboard.ClearFocus();
    }

    // ── results grid ─────────────────────────────────────────────────────────
    private const string FixedNumber = "#";
    private const string FixedActions = "";

    /// <summary>
    /// "#", one column per field of the active document type (saved order), then
    /// the row actions. Each field column shows the formatted value with a
    /// magnifier when its location in the PDF is known; editing stores what's typed.
    /// </summary>
    private void BuildColumns()
    {
        _rebuildingColumns = true;
        try
        {
            ResultsGrid.Columns.Clear();
            ResultsGrid.Columns.Add(new DataGridTemplateColumn
            {
                Header = FixedNumber, CellTemplate = (DataTemplate)Resources["RowNumberTemplate"],
                CanUserReorder = false, CanUserResize = false, IsReadOnly = true, Width = 44,
            });
            foreach (var col in _vm.CurrentColumns)
            {
                var i = RowVm.IndexOf(col);
                var readOnly = col == Fields.SourceFile;
                ResultsGrid.Columns.Add(new DataGridTemplateColumn
                {
                    Header = col,
                    CellTemplate = CellTemplate(i),
                    CellEditingTemplate = readOnly ? null : EditTemplate(i),
                    IsReadOnly = readOnly,
                    MinWidth = 90,
                    MaxWidth = col == Fields.SourceFile ? 360 : 300,
                    Width = DataGridLength.SizeToCells,
                });
            }
            ResultsGrid.Columns.Add(new DataGridTemplateColumn
            {
                Header = FixedActions, CellTemplate = (DataTemplate)Resources["RowActionsTemplate"],
                CanUserReorder = false, CanUserResize = false, IsReadOnly = true, Width = 72,
            });
        }
        finally
        {
            _rebuildingColumns = false;
        }
    }

    private const string Xmlns =
        "xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' " +
        "xmlns:app='clr-namespace:PdfXl.App;assembly=InsurancePolicyExtractor'";

    private static readonly Dictionary<string, DataTemplate> TemplateCache = new();

    private static DataTemplate CachedTemplate(string key, string xaml)
    {
        if (!TemplateCache.TryGetValue(key, out var t))
            TemplateCache[key] = t = (DataTemplate)XamlReader.Parse(xaml);
        return t;
    }

    private static DataTemplate CellTemplate(int i) => CachedTemplate($"cell{i}", $@"
<DataTemplate {Xmlns}>
  <DockPanel>
    <app:Glyph DockPanel.Dock='Right' Kind='search' Size='11' Margin='6,0,0,0' VerticalAlignment='Top'
               Foreground='{{DynamicResource Muted}}' ToolTip='Hover to preview from PDF'
               Visibility='{{Binding Cells[{i}].HasLocation, Converter={{StaticResource BoolVis}}}}' />
    <TextBlock Text='{{Binding Cells[{i}].Display, Mode=OneWay}}' TextWrapping='Wrap' VerticalAlignment='Center' />
  </DockPanel>
</DataTemplate>");

    private static DataTemplate EditTemplate(int i) => CachedTemplate($"edit{i}", $@"
<DataTemplate {Xmlns}>
  <TextBox Text='{{Binding Cells[{i}].Display, Mode=TwoWay, UpdateSourceTrigger=LostFocus}}'
           Style='{{StaticResource CellEditor}}' />
</DataTemplate>");

    /// <summary>The user dragged a header: save the new order of the field columns.</summary>
    private void OnColumnReordered(object? sender, DataGridColumnEventArgs e)
    {
        if (_rebuildingColumns) return;
        var order = ResultsGrid.Columns.OrderBy(c => c.DisplayIndex)
            .Select(c => c.Header as string ?? "")
            .Where(h => h != FixedNumber && h != FixedActions).ToList();
        _vm.SetColumnOrder(order);
        // Keep "#" first and the actions last whatever was dropped where.
        Dispatcher.BeginInvoke(BuildColumns, DispatcherPriority.Background);
    }

    // ── hover preview ────────────────────────────────────────────────────────
    private readonly DispatcherTimer _hoverTimer = new() { Interval = TimeSpan.FromMilliseconds(220) };
    private (RowVm Row, string Column)? _hovered;
    private static readonly Dictionary<string, BitmapSource> PreviewCache = new();

    private void OnGridMouseMove(object sender, MouseEventArgs e)
    {
        var pos = e.GetPosition(Root);
        PreviewPopup.HorizontalOffset = Math.Min(pos.X + 18, Math.Max(0, Root.ActualWidth - 580));
        PreviewPopup.VerticalOffset = pos.Y + 18;

        (RowVm, string)? target = null;
        if (e.OriginalSource is DependencyObject d && FindAncestor<DataGridCell>(d) is { } cell
            && cell.DataContext is RowVm row && cell.Column?.Header is string col
            && !cell.IsEditing && row.CanPreview && row.Row.Locations.ContainsKey(col))
        {
            target = (row, col);
        }
        if (target == _hovered) return;
        _hovered = target;
        _hoverTimer.Stop();
        if (target is null) PreviewPopup.IsOpen = false;
        else _hoverTimer.Start();
    }

    private void OnGridMouseLeave(object sender, MouseEventArgs e) => HidePreview();

    private void HidePreview()
    {
        _hovered = null;
        _hoverTimer.Stop();
        PreviewPopup.IsOpen = false;
    }

    private async void ShowPreview()
    {
        if (_hovered is not { } h) return;
        var path = h.Row.Row.SourcePath!;
        var loc = h.Row.Row.Locations[h.Column];
        var key = $"{path}|{loc.Page}|{string.Join(',', loc.Bbox)}";
        PreviewCaption.Text = $"{h.Column} — from PDF";
        PreviewStatus.Text = "Loading…";
        PreviewStatus.Visibility = Visibility.Visible;
        PreviewImage.Source = null;
        PreviewPopup.IsOpen = true;
        try
        {
            if (!PreviewCache.TryGetValue(key, out var img))
            {
                var png = await Task.Run(() => DocPreview.RenderCrop(path, loc.Page, loc.Bbox));
                img = ToBitmap(png);
                if (PreviewCache.Count > 64) PreviewCache.Clear();
                PreviewCache[key] = img;
            }
            if (_hovered != h) return; // moved on while rendering
            PreviewImage.Source = img;
            PreviewStatus.Visibility = Visibility.Collapsed;
        }
        catch (Exception ex)
        {
            if (_hovered != h) return;
            PreviewStatus.Text = ex is FileNotFoundException ? "The PDF has moved or been deleted." : "Preview unavailable";
        }
    }

    public static BitmapSource ToBitmap(byte[] png)
    {
        var img = new BitmapImage();
        using var ms = new MemoryStream(png);
        img.BeginInit();
        img.CacheOption = BitmapCacheOption.OnLoad;
        img.StreamSource = ms;
        img.EndInit();
        img.Freeze();
        return img;
    }

    internal static T? FindAncestor<T>(DependencyObject? d) where T : DependencyObject
    {
        while (d is not null and not T)
            d = d is Visual or System.Windows.Media.Media3D.Visual3D ? VisualTreeHelper.GetParent(d) : LogicalTreeHelper.GetParent(d);
        return d as T;
    }
}
