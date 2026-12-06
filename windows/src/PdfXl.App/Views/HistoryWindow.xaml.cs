using System.Windows;
using System.Windows.Input;
using PdfXl.App.Services;
using PdfXl.App.ViewModels;
using PdfXl.Core;
using PdfXl.Core.History;

namespace PdfXl.App.Views;

public partial class HistoryWindow : Window
{
    private readonly MainViewModel _vm;

    public sealed record Entry(HistoryTask Task, string Time, string TypeLabel, int Done, int Errors)
    {
        public bool HasDone => Done > 0;
        public bool HasErrors => Errors > 0;
        public bool IsEmpty => Done == 0 && Errors == 0;
        public string DoneText => $"{Done} done";
        public string ErrorText => $"{Errors} failed";
    }

    public HistoryWindow(MainViewModel vm)
    {
        InitializeComponent();
        WindowChromeHelper.Attach(this);
        _vm = vm;
        Load();
    }

    private void Load()
    {
        var tasks = _vm.Services.History.Tasks.Reverse().ToList(); // newest first
        Heading.Text = tasks.Count > 0 ? $"Task history ({tasks.Count})" : "Task history";
        List.ItemsSource = tasks.Select(t =>
        {
            // The type is detected from the rows themselves, like the Results tabs.
            var types = t.Rows.Select(r => r.Row.DocType).Distinct().ToList();
            var label = types.Count > 1 ? "Mixed" : types.Count == 1 ? types[0] : "—";
            return new Entry(t, t.Timestamp.ToLocalTime().ToString("g"), label, t.DoneCount, t.ErrorCount);
        }).ToList();
        if (_vm.LoadedTaskId is { } loaded) List.SelectedItem = ((List<Entry>)List.ItemsSource).FirstOrDefault(e => e.Task.Id == loaded);
        Empty.Visibility = tasks.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        List.Visibility = ClearButton.Visibility = tasks.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    private void Restore()
    {
        if (List.SelectedItem is not Entry e) return;
        _vm.RestoreTask(e.Task);
        Close();
    }

    private void OnPick(object sender, MouseButtonEventArgs e)
    {
        if (e.OriginalSource is DependencyObject d && MainWindow.FindAncestor<System.Windows.Controls.ListBoxItem>(d) is not null) Restore();
    }

    private void OnListKey(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter) Restore();
    }

    private void OnClear(object sender, RoutedEventArgs e)
    {
        if (MessageBox.Show(this, "Clear all task history? This cannot be undone.", "Clear history",
                MessageBoxButton.OKCancel, MessageBoxImage.Warning) != MessageBoxResult.OK) return;
        _vm.ClearHistory();
        Load();
    }
}
