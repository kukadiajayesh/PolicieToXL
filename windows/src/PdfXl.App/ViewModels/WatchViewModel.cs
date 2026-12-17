using System.Collections.ObjectModel;
using System.Windows.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using Microsoft.Win32;
using PdfXl.App.Services;
using PdfXl.Core.Watch;

namespace PdfXl.App.ViewModels;

/// <summary>The "Auto-extract from a folder" card.</summary>
public sealed partial class WatchViewModel : ObservableObject
{
    private readonly FolderWatcher _watcher;
    private readonly Action<string, string> _toast;
    private readonly Func<bool> _geminiReady;
    private readonly DispatcherTimer _poll = new();

    [ObservableProperty] private bool _enabled;
    [ObservableProperty] private string _folder = "";
    [ObservableProperty] private string _excel = "";
    [ObservableProperty] private string _folderText = "";
    [ObservableProperty] private string _excelText = "";
    [ObservableProperty] private string _model = "";
    [ObservableProperty] private string _pill = "";
    [ObservableProperty] private bool _pillWarn;
    [ObservableProperty] private string _statusLine = "";
    [ObservableProperty] private string _statusDetail = "";
    [ObservableProperty] private string _lastError = "";
    [ObservableProperty] private int _failedCount;
    [ObservableProperty] private bool _busy;

    public ObservableCollection<WatchEventVm> Events { get; } = [];

    public bool HasLastError => LastError.Length > 0;
    public bool HasFailed => FailedCount > 0;
    public string FailedText => $"{FailedCount} PDF{(FailedCount > 1 ? "s" : "")} failed";
    public string ToggleText => Enabled ? "Stop watching" : "Start watching";
    public string ToggleIcon => Enabled ? "eye-off" : "eye";
    public bool CanToggle => !Busy && (Enabled || (Folder.Length > 0 && _geminiReady()));
    public string ToggleTip => Folder.Length == 0 ? "Choose a folder first" : !_geminiReady() ? "Gemini isn't ready" : "";

    partial void OnLastErrorChanged(string value) => OnPropertyChanged(nameof(HasLastError));
    partial void OnFailedCountChanged(int value) { OnPropertyChanged(nameof(HasFailed)); OnPropertyChanged(nameof(FailedText)); }
    partial void OnEnabledChanged(bool value)
    {
        OnPropertyChanged(nameof(ToggleText));
        OnPropertyChanged(nameof(ToggleIcon));
        RefreshCanToggle();
        _poll.Interval = TimeSpan.FromSeconds(value ? 2.5 : 15);
    }
    partial void OnFolderChanged(string value) => RefreshCanToggle();
    partial void OnBusyChanged(bool value) => RefreshCanToggle();

    public void RefreshCanToggle()
    {
        OnPropertyChanged(nameof(CanToggle));
        OnPropertyChanged(nameof(ToggleTip));
    }

    public WatchViewModel(FolderWatcher watcher, Action<string, string> toast, Func<bool> geminiReady)
    {
        _watcher = watcher;
        _toast = toast;
        _geminiReady = geminiReady;
        _poll.Interval = TimeSpan.FromSeconds(15);
        _poll.Tick += (_, _) => Load(syncText: false);
        _poll.Start();
        Load(syncText: true);
    }

    /// <summary>Pull the watcher's status (polled: fast while watching, slow otherwise).</summary>
    public void Load(bool syncText) => Apply(_watcher.Status(), syncText);

    private void Apply(WatchStatus s, bool syncText)
    {
        Enabled = s.Settings.Enabled;
        Model = s.Settings.Model;
        if (syncText || FolderText == Folder) FolderText = s.Settings.Folder;
        if (syncText || ExcelText == Excel) ExcelText = s.Settings.Excel;
        Folder = s.Settings.Folder;
        Excel = s.Settings.Excel;
        Pill = s.PausedFor > 0 ? "Paused" : s.Current is not null ? "Extracting" : "Watching";
        PillWarn = s.PausedFor > 0 || s.LastError.Length > 0;
        StatusLine = s.Current is not null ? $"Extracting {s.Current} with {s.CurrentModel}"
            : s.PausedFor > 0 ? $"Rate-limited on every model — resuming in {s.PausedFor}s"
            : "Waiting for new PDFs…";
        StatusDetail = $" · {s.Queued} queued · {s.ProcessedSession} added this session"
                       + (s.UnsavedRows > 0 ? $" · {s.UnsavedRows} waiting to be saved" : "");
        LastError = s.LastError;
        FailedCount = s.Failed.Count;
        Events.Clear();
        foreach (var e in s.Events.Take(8))
            Events.Add(new WatchEventVm(e.Kind, e.Time.ToLocalTime().ToString("T"), e.Name,
                e.Kind == "done" ? $"{(e.Detail.Length > 0 ? e.Detail : "Insurance")} · {e.Model}" : e.Detail));
    }

    private void Update(Func<WatchStatus> change)
    {
        Busy = true;
        try { Apply(change(), syncText: true); }
        catch (Exception e)
        {
            _toast(e.Message, "error");
            // Enabled didn't change, so re-raise it: the OneWay toggle would otherwise keep the clicked state.
            OnPropertyChanged(nameof(Enabled));
        }
        finally { Busy = false; }
    }

    public void SetModel(string model)
    {
        if (Enabled && model.Length > 0 && Model != model) Update(() => _watcher.Configure(model: model));
    }

    [RelayCommand]
    private void Toggle() => Update(() => _watcher.Configure(enabled: !Enabled));

    [RelayCommand]
    private void CommitFolder()
    {
        if (FolderText != Folder) Update(() => _watcher.Configure(folder: FolderText.Trim()));
    }

    [RelayCommand]
    private void CommitExcel()
    {
        if (ExcelText != Excel) Update(() => _watcher.Configure(excel: ExcelText.Trim()));
    }

    [RelayCommand]
    private void BrowseFolder()
    {
        var start = FolderWatcher.ExpandUser(Folder);
        var dlg = new OpenFolderDialog
        {
            Title = "Choose the folder to watch for PDFs",
            InitialDirectory = Directory.Exists(start) ? start : Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments),
        };
        if (dlg.ShowDialog() == true) Update(() => _watcher.Configure(folder: dlg.FolderName));
    }

    [RelayCommand]
    private void BrowseExcel()
    {
        var current = FolderWatcher.ExpandUser(Excel);
        var dir = Path.GetDirectoryName(current);
        var dlg = new SaveFileDialog
        {
            Title = "Save extracted data to",
            Filter = "Excel workbook (*.xlsx)|*.xlsx",
            FileName = current.Length > 0 ? Path.GetFileName(current) : FolderWatcher.DefaultWorkbookName,
            InitialDirectory = dir is { Length: > 0 } && Directory.Exists(dir) ? dir : Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments),
            OverwritePrompt = false, // we append to an existing workbook, never replace it
        };
        if (dlg.ShowDialog() == true) Update(() => _watcher.Configure(excel: dlg.FileName));
    }

    [RelayCommand]
    private void OpenTarget(string what)
    {
        var target = FolderWatcher.ExpandUser(what == "folder" ? Folder : Excel);
        if (target.Length == 0 || !(File.Exists(target) || Directory.Exists(target)))
        {
            _toast("Nothing there yet — it's created when the first PDF is extracted.", "error");
            return;
        }
        try { Shell.Open(target); }
        catch (Exception e) { _toast($"Could not open it: {e.Message}", "error"); }
    }

    [RelayCommand]
    private void RetryFailed()
    {
        _watcher.RetryFailed();
        Load(syncText: false);
    }
}
