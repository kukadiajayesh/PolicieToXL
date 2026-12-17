using System.ComponentModel;
using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Markup;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Navigation;
using System.Windows.Threading;
using PdfXl.App.Services;
using PdfXl.App.ViewModels;
using PdfXl.Core;
using PdfXl.Core.Preview;

namespace PdfXl.App.Views;

public partial class MainWindow : Window
{
    private readonly MainViewModel _vm;
    private readonly DispatcherTimer _usageTimer = new() { Interval = TimeSpan.FromSeconds(5) };
    private bool _rebuildingColumns;
    private int _devTaps;
    private DateTime _lastDevTap;

    /// <summary>False while quitting for real; otherwise closing may just hide to the tray.</summary>
    public bool AllowClose { get; set; }

    /// <summary>Raised when the window hides to the tray instead of closing.</summary>
    public event Action? HiddenToTray;

    public MainWindow(MainViewModel vm)
    {
        InitializeComponent();
        WindowChromeHelper.Attach(this);
        _vm = vm;
        DataContext = vm;
        vm.ColumnsChanged += BuildColumns;
        vm.PropertyChanged += OnVmPropertyChanged;
        vm.Logs.CollectionChanged += (_, _) =>
        {
            if (LogList.Items.Count > 0) LogList.ScrollIntoView(LogList.Items[^1]);
        };
        _hoverTimer.Tick += (_, _) => { _hoverTimer.Stop(); ShowPreview(); };
        _usageTimer.Tick += (_, _) => { if (_vm.ActiveNav == "usage") _vm.RefreshUsage(); };
        _usageTimer.Start();
        Closed += (_, _) => _usageTimer.Stop();
        BuildColumns();
        RefreshSettingsPanel();

        System.Windows.Data.CollectionViewSource.GetDefaultView(vm.HistoryEntries)
            .GroupDescriptions.Add(new System.Windows.Data.PropertyGroupDescription(nameof(MainViewModel.HistoryEntryVm.Group)));

        StateChanged += (_, _) => UpdateMaximizeState();
        PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.K && Keyboard.Modifiers == ModifierKeys.Control)
            {
                SearchBox.Focus();
                SearchBox.SelectAll();
                e.Handled = true;
            }
        };
    }

    // ── custom title bar ─────────────────────────────────────────────────────
    private void UpdateMaximizeState()
    {
        // A maximized chrome window overhangs the screen by its resize border; pull the content back in.
        var max = WindowState == WindowState.Maximized;
        Frame.Margin = max ? SystemParameters.WindowResizeBorderThickness : new Thickness(0);
        MaxButton.Content = max ? "" : "";
        MaxButton.SetValue(System.Windows.Automation.AutomationProperties.NameProperty, max ? "Restore" : "Maximize");
    }

    private void OnOpenDataFolder(object sender, RoutedEventArgs e) =>
        Process.Start(new ProcessStartInfo(AppPaths.DataDir) { UseShellExecute = true });

    private void OnMinimize(object sender, RoutedEventArgs e) => WindowState = WindowState.Minimized;

    private void OnMaximize(object sender, RoutedEventArgs e) =>
        WindowState = WindowState == WindowState.Maximized ? WindowState.Normal : WindowState.Maximized;

    private void OnCloseClick(object sender, RoutedEventArgs e) => Close();

    private void OnSearchKey(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter)
        {
            _vm.NavigateCommand.Execute("extract");
            e.Handled = true;
        }
        else if (e.Key == Key.Escape)
        {
            _vm.SearchText = "";
            e.Handled = true;
        }
    }

    private void OnVmPropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(MainViewModel.ActiveNav) && _vm.ActiveNav == "settings")
            RefreshSettingsPanel();
    }

    // ── closing ──────────────────────────────────────────────────────────────
    protected override void OnClosing(CancelEventArgs e)
    {
        if (!AllowClose && _vm.Watch.Enabled)
        {
            e.Cancel = true;
            Hide();
            HiddenToTray?.Invoke();
            return;
        }
        base.OnClosing(e);
    }

    // ── header actions & verify dialog ───────────────────────────────────────
    private void OnStatusPillClick(object sender, RoutedEventArgs e)
    {
        if (_vm.IsNoKey) _vm.NavigateCommand.Execute("settings");
        else if (_vm.IsGeminiError) _vm.RetryGeminiCommand.Execute(null);
        else if (_vm.IsGeminiOk) _vm.NavigateCommand.Execute("usage");
    }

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
        _dragSeq++;
        _vm.Dragging = ok;
        e.Handled = true;
    }

    private int _dragSeq;

    private void OnDragLeave(object sender, DragEventArgs e)
    {
        // DragLeave also fires when the pointer crosses the card's child elements, immediately
        // followed by DragOver. Clear on the next dispatcher pass unless a DragOver arrived
        // first: no flicker inside the card, and Esc / leaving the window still clears it.
        var seq = _dragSeq;
        Dispatcher.BeginInvoke(() => { if (seq == _dragSeq) _vm.Dragging = false; },
            System.Windows.Threading.DispatcherPriority.Input);
    }

    private void OnDrop(object sender, DragEventArgs e)
    {
        _vm.Dragging = false;
        if (e.Data.GetData(DataFormats.FileDrop) is string[] paths) _vm.AddPaths(paths);
    }

    private void OnDropZoneClick(object sender, MouseButtonEventArgs e)
    {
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

    // ── inline history page ──────────────────────────────────────────────────
    private void OnHistoryPick(object sender, MouseButtonEventArgs e)
    {
        if (e.OriginalSource is DependencyObject d && FindAncestor<ListBoxItem>(d) is not null
            && HistoryList.SelectedItem is MainViewModel.HistoryEntryVm entry)
        {
            _vm.RestoreTask(entry.Task);
        }
    }

    private void OnHistoryKey(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter && HistoryList.SelectedItem is MainViewModel.HistoryEntryVm entry)
            _vm.RestoreTask(entry.Task);
    }

    private void OnClearHistory(object sender, RoutedEventArgs e)
    {
        if (MessageBox.Show(this, "Clear all task history? This cannot be undone.", "Clear history",
                MessageBoxButton.OKCancel, MessageBoxImage.Warning) != MessageBoxResult.OK) return;
        _vm.ClearHistory();
    }

    // ── inline settings page ─────────────────────────────────────────────────
    private void RefreshSettingsPanel()
    {
        var info = _vm.Services.Config.GeminiKeyInfo();
        SettingsKeyCurrent.Visibility = info.KeySet ? Visibility.Visible : Visibility.Collapsed;
        SettingsNoKey.Visibility = info.KeySet ? Visibility.Collapsed : Visibility.Visible;
        SettingsKeyMasked.Text = info.Masked;
        var env = info.Source == "env";
        SettingsKeyEnvNote.Visibility = env ? Visibility.Visible : Visibility.Collapsed;
        SettingsRemoveButton.Visibility = env ? Visibility.Collapsed : Visibility.Visible;
        SettingsKeyEntry.Visibility = env ? Visibility.Collapsed : Visibility.Visible;
        SettingsKeyInput.ToolTip = info.KeySet ? "Paste a new key to replace it" : "Paste Gemini API key";
        SettingsSaveButton.IsEnabled = SettingsKeyInput.Password.Trim().Length > 0;
        SettingsConcurrencyBox.Text = _vm.Services.Concurrency.ToString();
    }

    private void ShowSettingsError(string? message)
    {
        SettingsKeyError.Text = message ?? "";
        SettingsKeyErrorRow.Visibility = string.IsNullOrEmpty(message) ? Visibility.Collapsed : Visibility.Visible;
    }

    private void OnSettingsKeyChanged(object sender, RoutedEventArgs e) =>
        SettingsSaveButton.IsEnabled = SettingsKeyInput.Password.Trim().Length > 0;

    private void OnSettingsKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter && SettingsSaveButton.IsEnabled) OnSettingsSaveKey(sender, e);
    }

    private async void OnSettingsSaveKey(object sender, RoutedEventArgs e)
    {
        ShowSettingsError(null);
        SettingsSaveButton.IsEnabled = SettingsKeyInput.IsEnabled = false;
        SettingsSaveButton.Content = "Validating…";
        try
        {
            var status = await _vm.Services.Extraction.SaveKeyAsync(SettingsKeyInput.Password);
            if (!status.Ok)
            {
                ShowSettingsError(status.Error);
                return;
            }
            SettingsKeyInput.Clear();
            _vm.ApplyGeminiStatus(status);
            _vm.Flash("Gemini API key saved.");
            RefreshSettingsPanel();
        }
        finally
        {
            SettingsSaveButton.Content = "Save key";
            SettingsKeyInput.IsEnabled = true;
            SettingsSaveButton.IsEnabled = SettingsKeyInput.Password.Trim().Length > 0;
        }
    }

    private async void OnSettingsRemoveKey(object sender, RoutedEventArgs e)
    {
        try
        {
            _vm.Services.Extraction.RemoveKey();
        }
        catch (Exception ex)
        {
            ShowSettingsError($"Could not update config: {ex.Message}");
            return;
        }
        RefreshSettingsPanel();
        await _vm.CheckGeminiAsync(refresh: false);
    }

    private void OnSettingsConcurrencyCommit(object sender, RoutedEventArgs e)
    {
        // A typo keeps the current value instead of silently dropping to 1.
        if (int.TryParse(SettingsConcurrencyBox.Text, out var n)) _vm.Services.Concurrency = n;
        SettingsConcurrencyBox.Text = _vm.Services.Concurrency.ToString();
    }

    /// <summary>Five quick taps on the Settings page title toggle developer options.</summary>
    private void OnPageTitleTap(object sender, MouseButtonEventArgs e)
    {
        if (_vm.ActiveNav != "settings") return;
        var now = DateTime.UtcNow;
        _devTaps = (now - _lastDevTap).TotalMilliseconds < 1500 ? _devTaps + 1 : 1;
        _lastDevTap = now;
        if (_devTaps < 5) return;
        _devTaps = 0;
        _vm.DevOptions = !_vm.DevOptions;
        _vm.Flash(_vm.DevOptions ? "Developer mode enabled." : "Developer mode disabled.");
        RefreshSettingsPanel();
    }

    private void OnExternalLink(object sender, RequestNavigateEventArgs e)
    {
        Process.Start(new ProcessStartInfo(e.Uri.AbsoluteUri) { UseShellExecute = true })?.Dispose();
        e.Handled = true;
    }

    // ── results grid ─────────────────────────────────────────────────────────
    private const string FixedNumber = "#";
    private const string FixedActions = "";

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
                    MinWidth = 96,
                    MaxWidth = col == Fields.SourceFile ? 360 : 300,
                    Width = DataGridLength.SizeToCells,
                });
            }
            ResultsGrid.Columns.Add(new DataGridTemplateColumn
            {
                Header = FixedActions, CellTemplate = (DataTemplate)Resources["RowActionsTemplate"],
                CanUserReorder = false, CanUserResize = false, IsReadOnly = true, Width = 76,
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

    private void OnColumnReordered(object? sender, DataGridColumnEventArgs e)
    {
        if (_rebuildingColumns) return;
        var order = ResultsGrid.Columns.OrderBy(c => c.DisplayIndex)
            .Select(c => c.Header as string ?? "")
            .Where(h => h != FixedNumber && h != FixedActions).ToList();
        _vm.SetColumnOrder(order);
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
            if (_hovered != h) return;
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
