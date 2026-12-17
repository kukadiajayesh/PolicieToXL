using System.Collections.ObjectModel;
using System.Windows;
using System.Windows.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using Microsoft.Win32;
using PdfXl.App.Services;
using PdfXl.Core;
using PdfXl.Core.Extraction;
using PdfXl.Core.Formatting;
using PdfXl.Core.History;
using PdfXl.Core.Logging;
using PdfXl.Core.Usage;

namespace PdfXl.App.ViewModels;

/// <summary>
/// The main window: Gemini model choice, the drop queue and its extraction
/// pipeline, the results grid and task history. Port of App.jsx's state and handlers.
/// </summary>
public sealed partial class MainViewModel : ObservableObject
{
    public AppServices Services { get; }
    public WatchViewModel Watch { get; }

    // ── navigation (Windows 11 NavigationView) ───────────────────────────────
    /// <summary>"extract" | "watch" | "history" | "usage" | "settings" | "logs"</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(ActivePageTitle), nameof(IsExtractPage))]
    private string _activeNav = "extract";

    public string ActivePageTitle => ActiveNav switch
    {
        "watch" => "Folder watch",
        "history" => "History",
        "usage" => "Usage & limits",
        "settings" => "Settings",
        "logs" => "Developer logs",
        _ => "Extract policies",
    };

    public bool IsExtractPage => ActiveNav == "extract";

    [RelayCommand]
    private void Navigate(string nav)
    {
        ActiveNav = nav;
        if (nav == "history") RefreshHistory();
        else if (nav == "usage") RefreshUsage();
    }

    // ── inline history & usage collections ───────────────────────────────────
    public sealed record HistoryEntryVm(HistoryTask Task, string Time, string TypeLabel, int Done, int Errors, bool IsLoaded,
        string Group, string Clock, string Title, string Detail)
    {
        public bool HasDone => Done > 0;
        public bool HasErrors => Errors > 0;
        public bool IsEmpty => Done == 0 && Errors == 0;
        public string DoneText => $"{Done} done";
        public string ErrorText => $"{Errors} failed";
    }

    public sealed record UsageLineVm(string Name, bool Current, string Rpm, string Tpm, string Rpd, string Tpd, string Left, string LeftKind, string? LeftTip);

    public ObservableCollection<HistoryEntryVm> HistoryEntries { get; } = [];
    public ObservableCollection<UsageLineVm> UsageLines { get; } = [];

    [ObservableProperty] private int _historyCount;
    [ObservableProperty] private string _totalRequestsToday = "0";
    [ObservableProperty] private string _totalTokensToday = "0";

    public bool HasHistory => HistoryCount > 0;

    partial void OnHistoryCountChanged(int value) => OnPropertyChanged(nameof(HasHistory));

    public void RefreshHistory()
    {
        var tasks = Services.History.Tasks.Reverse().ToList();
        HistoryEntries.Clear();
        var q = HistorySearch.Trim();
        foreach (var t in tasks)
        {
            var types = t.Rows.Select(r => r.Row.DocType).Distinct().ToList();
            if (HistoryFilter != "all" && !types.Contains(HistoryFilter)) continue;
            var files = t.Rows.Select(r => r.Row.Values.GetValueOrDefault(Fields.SourceFile) ?? "").Where(f => f.Length > 0).Distinct().ToList();
            if (q.Length > 0 && !files.Any(f => f.Contains(q, StringComparison.OrdinalIgnoreCase))
                && !t.Rows.Any(r => r.Row.Values.Values.Any(v => v?.Contains(q, StringComparison.OrdinalIgnoreCase) == true)))
                continue;
            var label = types.Count > 1 ? "Mixed" : types.Count == 1 ? types[0] : "—";
            var local = t.Timestamp.ToLocalTime();
            var group = local.Date == DateTime.Today ? "Today" : local.Date == DateTime.Today.AddDays(-1) ? "Yesterday" : local.ToString("MMMM d, yyyy");
            var title = $"{label} · {files.Count} file{(files.Count == 1 ? "" : "s")}";
            var detail = files.Count == 0 ? "No files" : files.Count == 1 ? files[0] : $"{files[0]} + {files.Count - 1} more";
            HistoryEntries.Add(new HistoryEntryVm(t, local.ToString("g"), label, t.DoneCount, t.ErrorCount, LoadedTaskId == t.Id,
                group, local.ToString("t"), title, detail));
        }
        HistoryCount = Services.History.Tasks.Count;
    }

    [ObservableProperty] private string _historySearch = "";
    [ObservableProperty] private string _historyFilter = "all";
    partial void OnHistorySearchChanged(string value) => RefreshHistory();
    partial void OnHistoryFilterChanged(string value) => RefreshHistory();

    [RelayCommand]
    private void SetHistoryFilter(string filter) => HistoryFilter = filter;

    // ── toast ────────────────────────────────────────────────────────────────
    private readonly DispatcherTimer _toastTimer = new() { Interval = TimeSpan.FromSeconds(4) };
    [ObservableProperty] private string _toastText = "";
    [ObservableProperty] private bool _toastIsError;
    [ObservableProperty] private bool _toastVisible;

    public void Flash(string message, string kind = "info")
    {
        ToastText = message;
        ToastIsError = kind == "error";
        ToastVisible = true;
        _toastTimer.Stop(); // restart, so an older toast's timer can't hide a newer toast early
        _toastTimer.Start();
    }

    // ── Gemini ───────────────────────────────────────────────────────────────
    /// <summary>"checking" | "ok" | "no-key" | "error"</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsGeminiOk), nameof(IsChecking), nameof(IsNoKey), nameof(IsGeminiError), nameof(HasGeminiIssue), nameof(GeminiStatusLabel), nameof(CanAddFiles), nameof(DropTitle), nameof(DropSubtitle))]
    private string _geminiState = "checking";

    [ObservableProperty] private string _geminiError = "";
    [ObservableProperty] private ModelItemVm? _selectedModel;
    [ObservableProperty] private bool _modelListOpen;
    public ObservableCollection<ModelItemVm> Models { get; } = [];
    public UsageSnapshot? Usage { get; private set; }
    private int _geminiRetries;
    private readonly DispatcherTimer _geminiRetry = new();

    public bool IsGeminiOk => GeminiState == "ok";
    public bool IsChecking => GeminiState == "checking";
    public bool IsNoKey => GeminiState == "no-key";
    public bool IsGeminiError => GeminiState == "error";
    public bool HasGeminiIssue => IsNoKey || IsGeminiError;
    public string GeminiStatusLabel => GeminiState switch
    {
        "ok" => "Gemini Ready",
        "checking" => "Checking…",
        "no-key" => "No API Key",
        _ => "Gemini Error",
    };

    // ── queue + results ─────────────────────────────────────────────────────
    public ObservableCollection<QueueItemVm> Queue { get; } = [];
    private readonly List<RowVm> _rows = [];
    public ObservableCollection<RowVm> VisibleRows { get; } = [];

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(CanStartNewTask), nameof(CanCopy))]
    private bool _busy;

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(CanAddFiles), nameof(IsViewingSavedTask), nameof(DropTitle), nameof(DropSubtitle))]
    private long? _loadedTaskId;

    [ObservableProperty] private string _activeType = Fields.Insurance;
    [ObservableProperty] private bool _hasMixedTypes;
    [ObservableProperty] private int _insuranceCount;
    [ObservableProperty] private int _fitnessCount;
    [ObservableProperty] private int _rowCount;
    [ObservableProperty] private bool _dragging;

    private long? _currentTaskId;

    public bool CanAddFiles => IsGeminiOk && LoadedTaskId is null;
    public bool IsViewingSavedTask => LoadedTaskId is not null;
    public bool HasQueue => Queue.Count > 0;
    public bool HasRows => RowCount > 0;
    public bool ShowCompactIntake => HasRows || HasQueue;
    /// <summary>The full drop card shows until there are results with no queue; with a queue it sits beside it.</summary>
    public bool ShowHeroIntake => !ShowCompactIntake || HasQueue;
    public bool ShowCompactStrip => ShowCompactIntake && !HasQueue;
    public bool CanStartNewTask => !Busy && (RowCount > 0 || Queue.Count > 0);
    public bool CanCopy => !Busy && RowCount > 0;
    public string DropTitle => LoadedTaskId is not null ? "Viewing a saved task" : IsGeminiOk ? "Drag & drop PDFs here" : "";
    public string DropSubtitle => LoadedTaskId is not null ? "Start a new task to upload more files."
        : IsGeminiOk ? "or click to pick files" : "Waiting for Gemini models to load…";

    /// <summary>Columns of the active tab, in the saved order.</summary>
    public IReadOnlyList<string> CurrentColumns =>
        Fields.ApplyOrder(Fields.ColumnsFor(ActiveType), Services.ColumnOrder.GetValueOrDefault(ActiveType));

    public bool HasCustomColumnOrder => Services.ColumnOrder.ContainsKey(ActiveType);

    /// <summary>Raised when the grid's columns must be rebuilt (tab or order changed).</summary>
    public event Action? ColumnsChanged;

    // ── theme / backdrop / dev options / logs ────────────────────────────────
    [ObservableProperty] private string _theme;
    [ObservableProperty] private string _backdrop;
    [ObservableProperty] private string _accent;
    public string VersionText { get; } =
        "Version " + (System.Reflection.Assembly.GetExecutingAssembly().GetName().Version?.ToString(3) ?? "1.0.0");
    [ObservableProperty] private bool _notify;
    [ObservableProperty] private bool _startWithWindows;
    partial void OnNotifyChanged(bool value) => Services.NotifyEnabled = value;
    partial void OnStartWithWindowsChanged(bool value) => StartupRegistration.Set(value);
    [ObservableProperty] private string _searchText = "";
    [ObservableProperty] private bool _devOptions;
    public ObservableCollection<string> Logs { get; } = [];

    public bool SupportsBackdrop => WindowChromeHelper.SupportsSystemBackdrop;
    public string ThemeLabel => Theme switch { "light" => "Light", "dark" => "Dark", _ => "System" };
    public string ThemeIcon => Theme switch { "light" => "sun", "dark" => "moon", _ => "monitor" };

    public event Action? QuitRequested;

    public MainViewModel(AppServices services)
    {
        Services = services;
        _theme = services.Theme;
        _backdrop = services.Backdrop;
        _accent = services.Accent;
        _devOptions = services.DevOptions;
        PropertyChanged += (_, e) =>
        {
            if (e.PropertyName is nameof(ShowCompactIntake) or nameof(HasQueue))
            {
                OnPropertyChanged(nameof(ShowHeroIntake));
                OnPropertyChanged(nameof(ShowCompactStrip));
            }
        };
        _notify = services.NotifyEnabled;
        _startWithWindows = StartupRegistration.IsEnabled();
        _toastTimer.Tick += (_, _) => { _toastTimer.Stop(); ToastVisible = false; };
        _geminiRetry.Tick += async (_, _) => { _geminiRetry.Stop(); await CheckGeminiAsync(false); };
        Watch = new WatchViewModel(services.Watcher, Flash, () => IsGeminiOk);
        Queue.CollectionChanged += (_, _) =>
        {
            OnPropertyChanged(nameof(HasQueue));
            OnPropertyChanged(nameof(ShowCompactIntake));
            OnPropertyChanged(nameof(CanStartNewTask));
        };

        RefreshHistory();

        foreach (var line in Log.Snapshot().TakeLast(100)) Logs.Add(line);
        Log.LineAdded += line => Application.Current?.Dispatcher.BeginInvoke(() =>
        {
            Logs.Add(line);
            while (Logs.Count > 100) Logs.RemoveAt(0);
        });
    }

    partial void OnThemeChanged(string value)
    {
        Services.Theme = value;
        ThemeManager.Apply(value);
        OnPropertyChanged(nameof(ThemeLabel));
        OnPropertyChanged(nameof(ThemeIcon));
    }

    partial void OnAccentChanged(string value)
    {
        Services.Accent = value;
        ThemeManager.SetAccent(value);
    }

    partial void OnSearchTextChanged(string value) => RefreshVisible();

    [RelayCommand]
    private void SetAccent(string accent) => Accent = accent;

    partial void OnBackdropChanged(string value)
    {
        Services.Backdrop = value;
        WindowChromeHelper.SetBackdrop(value);
    }

    partial void OnDevOptionsChanged(bool value) => Services.DevOptions = value;

    [RelayCommand]
    private void CycleTheme() => Theme = ThemeManager.Next(Theme);

    [RelayCommand]
    private void SetTheme(string theme) => Theme = theme;

    [RelayCommand]
    private void SetBackdrop(string backdrop) => Backdrop = backdrop;

    [RelayCommand]
    private void Quit() => QuitRequested?.Invoke();

    // ── Gemini status ────────────────────────────────────────────────────────
    public async Task CheckGeminiAsync(bool refresh)
    {
        GeminiState = "checking";
        GeminiError = "";
        var status = await Services.Extraction.GetStatusAsync(refresh);
        ApplyGeminiStatus(status);
    }

    [RelayCommand]
    private Task RetryGemini() => CheckGeminiAsync(true);

    public void ApplyGeminiStatus(GeminiStatus status)
    {
        if (status.Ok)
        {
            var keep = SelectedModel?.Name;
            Models.Clear();
            foreach (var m in status.Models) Models.Add(new ModelItemVm(m.Name, m.Recommended));
            SelectedModel = Models.FirstOrDefault(m => m.Name == keep)
                            ?? Models.FirstOrDefault(m => m.Recommended) ?? Models.FirstOrDefault();
            GeminiState = "ok";
            _geminiRetries = 0;
            RefreshUsage();
        }
        else
        {
            GeminiError = status.Error.Length > 0 ? status.Error : "Gemini not reachable";
            GeminiState = Services.Config.GeminiKey().Length > 0 ? "error" : "no-key";
            if (GeminiState == "error")
            {
                // Back off 10 s → 5 min: retrying at once loops forever on a bad key or while offline.
                _geminiRetry.Interval = TimeSpan.FromMilliseconds(Math.Min(300_000, 10_000 * Math.Pow(2, _geminiRetries++)));
                _geminiRetry.Start();
            }
        }
        Watch.RefreshCanToggle();
    }

    partial void OnSelectedModelChanged(ModelItemVm? value)
    {
        if (value is null) return;
        ModelListOpen = false;
        SettingsModelOpen = false;
        // A different model may well succeed where the last one failed.
        foreach (var it in Queue.Where(i => i.Status == ItemStatus.Error))
        {
            it.Status = ItemStatus.Pending;
            it.Error = null;
        }
        Watch.SetModel(value.Name);
        RefreshUsage();
        MaybeRun();
    }

    /// <summary>Usage badges: "12/20" once the daily limit is known, "12 today" before that, "wait Ns" while blocked.</summary>
    public void RefreshUsage()
    {
        if (Models.Count == 0)
        {
            UsageLines.Clear();
            TotalRequestsToday = "0";
            TotalTokensToday = "0";
            return;
        }
        Usage = Services.Usage.Snapshot(Models.Select(m => m.Name));
        long totalRpd = 0, totalTpd = 0;
        foreach (var m in Models)
        {
            if (!Usage.Models.TryGetValue(m.Name, out var u)) continue;
            var used = u.Used["rpd"];
            totalRpd += used;
            totalTpd += u.Used.GetValueOrDefault("tpd");
            var lim = u.Limits.GetValueOrDefault("rpd");
            if (u.RetryIn > 0) { m.BadgeText = $"wait {FormatWait(u.RetryIn)}"; m.BadgeKind = "out"; }
            else if (lim > 0)
            {
                var left = lim - used;
                m.BadgeText = $"{used}/{lim}";
                m.BadgeKind = left <= 0 ? "out" : (double)left / lim < 0.2 ? "low" : "";
            }
            else { m.BadgeText = used > 0 ? $"{used} today" : ""; m.BadgeKind = ""; }
        }
        TotalRequestsToday = totalRpd.ToString("N0");
        TotalTokensToday = totalTpd.ToString("N0");

        static string Cell(ModelUsage u, string k)
        {
            var used = u.Used.GetValueOrDefault(k);
            return u.Limits.TryGetValue(k, out var lim) && lim > 0 ? $"{used:N0} / {lim:N0}" : $"{used:N0}";
        }

        var current = SelectedModel?.Name;
        var names = Models.Select(m => m.Name).OrderBy(n => n == current ? 0 : 1).ToList();
        UsageLines.Clear();
        var allLines = new List<UsageLineVm>();
        foreach (var n in names)
        {
            var u = Usage.Models.GetValueOrDefault(n)
                    ?? new ModelUsage(new Dictionary<string, long> { ["rpm"] = 0, ["tpm"] = 0, ["rpd"] = 0, ["tpd"] = 0 }, new Dictionary<string, long>(), 0);
            string left, kind;
            string? tip = null;
            if (u.RetryIn > 0) { left = $"Rate-limited · {FormatWait(u.RetryIn)}"; kind = "out"; }
            else if (u.Limits.TryGetValue("rpd", out var lim) && lim > 0)
            {
                var l = Math.Max(0, lim - u.Used["rpd"]);
                left = $"{l:N0} requests";
                kind = l == 0 ? "out" : (double)l / lim < 0.2 ? "low" : "";
            }
            else { left = "Unknown"; kind = "unknown"; tip = "Not known until Google reports this model's daily limit"; }
            allLines.Add(new UsageLineVm(n, n == current, Cell(u, "rpm"), Cell(u, "tpm"), Cell(u, "rpd"), Cell(u, "tpd"), left, kind, tip));
        }

        UsageAllCount = allLines.Count;
        UsageLimitedCount = allLines.Count(l => l.LeftKind == "out");
        UsageAvailableCount = UsageAllCount - UsageLimitedCount;
        foreach (var l in allLines.Where(l => UsageFilter switch
        {
            "available" => l.LeftKind != "out",
            "limited" => l.LeftKind == "out",
            _ => true,
        })) UsageLines.Add(l);

        var active = allLines.FirstOrDefault(l => l.Current);
        ActiveModelLimited = active?.LeftKind == "out";
        ActiveModelStatus = ActiveModelLimited ? "Rate-limited" : "Available";
        AlternativeModel = ActiveModelLimited ? allLines.FirstOrDefault(l => !l.Current && l.LeftKind != "out")?.Name : null;
        OnPropertyChanged(nameof(HasAlternativeModel));
        ResetsIn = TimeUntilPacificMidnight();
        UsageBanner = ActiveModelLimited
            ? $"{active!.Name} resets in {ResetsIn}. Extraction can keep going on a model that still has quota."
            : "";

        OnPropertyChanged(nameof(Usage));
    }

    [ObservableProperty] private string _usageFilter = "all";
    [ObservableProperty] private int _usageAllCount;
    [ObservableProperty] private int _usageAvailableCount;
    [ObservableProperty] private int _usageLimitedCount;
    [ObservableProperty] private bool _activeModelLimited;
    [ObservableProperty] private string _activeModelStatus = "Available";
    [ObservableProperty] private string? _alternativeModel;
    [ObservableProperty] private string _resetsIn = "";
    [ObservableProperty] private string _usageBanner = "";
    public bool HasAlternativeModel => AlternativeModel is not null;
    public string SwitchModelLabel => AlternativeModel is null ? "" : $"Switch to {AlternativeModel}";
    partial void OnAlternativeModelChanged(string? value) => OnPropertyChanged(nameof(SwitchModelLabel));
    partial void OnUsageFilterChanged(string value) => RefreshUsage();

    [RelayCommand]
    private void SetUsageFilter(string filter) => UsageFilter = filter;

    [RelayCommand]
    private void SwitchToAlternative()
    {
        if (AlternativeModel is { } name && Models.FirstOrDefault(m => m.Name == name) is { } m) SelectedModel = m;
    }

    private static string FormatWait(long seconds) =>
        seconds >= 3600 ? $"{seconds / 3600} h {seconds % 3600 / 60} m" : seconds >= 60 ? $"{seconds / 60} m" : $"{seconds}s";

    [ObservableProperty] private bool _settingsModelOpen;

    /// <summary>Gemini counters reset at midnight Pacific time.</summary>
    private static string TimeUntilPacificMidnight()
    {
        TimeZoneInfo tz;
        try { tz = TimeZoneInfo.FindSystemTimeZoneById("Pacific Standard Time"); }
        catch (Exception) { tz = TimeZoneInfo.Utc; }
        var now = TimeZoneInfo.ConvertTime(DateTimeOffset.UtcNow, tz);
        var left = now.Date.AddDays(1) - now.DateTime;
        return $"{(int)left.TotalHours} h {left.Minutes} m";
    }

    [RelayCommand]
    private void ToggleModelList()
    {
        if (!ModelListOpen) RefreshUsage();
        ModelListOpen = !ModelListOpen;
    }

    // ── adding files ─────────────────────────────────────────────────────────
    [RelayCommand]
    private void PickFiles()
    {
        if (!CanAddFiles) return;
        var dlg = new OpenFileDialog { Filter = "PDF files (*.pdf)|*.pdf", Multiselect = true, Title = "Add policy PDFs" };
        if (dlg.ShowDialog() == true) AddPaths(dlg.FileNames);
    }

    [RelayCommand]
    private void PickFolder()
    {
        if (!CanAddFiles) return;
        var dlg = new OpenFolderDialog { Title = "Add every PDF in a folder" };
        if (dlg.ShowDialog() == true) AddPaths([dlg.FolderName]);
    }

    /// <summary>Files and folders (searched recursively, like the browser's folder picker) from a drop or a picker.</summary>
    public void AddPaths(IEnumerable<string> paths)
    {
        if (!IsGeminiOk)
        {
            Flash("Waiting for Gemini models to load — try again in a moment.", "error");
            return;
        }
        if (LoadedTaskId is not null)
        {
            Flash("You're viewing a saved task — start a new task to upload more files.", "error");
            return;
        }
        var pdfs = new List<string>();
        foreach (var p in paths)
        {
            if (Directory.Exists(p))
            {
                try
                {
                    pdfs.AddRange(Directory.EnumerateFiles(p, "*", SearchOption.AllDirectories)
                        .Where(f => f.EndsWith(".pdf", StringComparison.OrdinalIgnoreCase)).Order(StringComparer.OrdinalIgnoreCase));
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException)
                {
                    Flash($"Could not read {p}: {e.Message}", "error");
                }
            }
            else if (p.EndsWith(".pdf", StringComparison.OrdinalIgnoreCase) && File.Exists(p))
            {
                pdfs.Add(p);
            }
        }
        if (pdfs.Count == 0)
        {
            Flash("No PDF files in that drop.", "error");
            return;
        }
        // Everything dropped before "Start new task" belongs to one history entry.
        _currentTaskId ??= Services.History.StartTask().Id;
        foreach (var p in pdfs)
            Queue.Add(new QueueItemVm { Id = TaskHistoryStore.NewId(), Name = Path.GetFileName(p), Path = Path.GetFullPath(p), TaskId = _currentTaskId.Value });
        MaybeRun();
    }

    // ── extraction pipeline ─────────────────────────────────────────────────
    /// <summary>Extraction starts as soon as files are queued; a finished run picks up files added meanwhile.</summary>
    private void MaybeRun()
    {
        if (!Busy && IsGeminiOk && Queue.Any(i => i.Status == ItemStatus.Pending)) _ = RunAllAsync();
    }

    private async Task RunAllAsync()
    {
        Busy = true;
        try
        {
            while (true)
            {
                var targets = Queue.Where(i => i.Status == ItemStatus.Pending).ToList();
                if (targets.Count == 0) break;
                var order = Queue.Select((it, i) => (it.Id, i)).ToDictionary(x => x.Id, x => x.i);
                var limit = Math.Min(Services.Concurrency, targets.Count);
                int next = 0;
                async Task Worker()
                {
                    while (next < targets.Count)
                    {
                        var item = targets[next++]; // UI thread only: no race on next
                        // Skip files removed (or cleared) after this run started.
                        if (!Queue.Contains(item) || item.Status != ItemStatus.Pending) continue;
                        await ExtractOneAsync(item, order.GetValueOrDefault(item.Id));
                    }
                }
                await Task.WhenAll(Enumerable.Range(0, limit).Select(_ => Worker()));
            }
        }
        finally
        {
            Busy = false;
        }
        RefreshUsage();
        Flash("Done processing.");
    }

    private async Task ExtractOneAsync(QueueItemVm item, int orderIdx)
    {
        item.Status = ItemStatus.Reading;
        item.Error = null;
        // Chosen model first, the rest as fallbacks for retryable failures (rate limit, overloaded, unknown model).
        var chosen = SelectedModel?.Name ?? "";
        var models = new[] { chosen }.Concat(Models.Select(m => m.Name).Where(n => n != chosen)).ToList();
        string? lastErr = null, worked = null;
        ExtractedRow? result = null;
        foreach (var model in models)
        {
            item.UsedModel = model;
            try
            {
                result = await Services.Extraction.ExtractAsync(item.Path, model);
                worked = model;
                break;
            }
            catch (Exception e)
            {
                lastErr = e.Message;
                if (!GeminiException.IsRetryable(e)) break;
            }
        }
        if (result is not null)
        {
            result.Values[Fields.SourceFile] = item.Name;
            if (Queue.Contains(item)) AddRow(new RowVm(result, item.Id, item.TaskId) { QueueId = item.Id, Order = orderIdx });
            item.Status = ItemStatus.Done;
            item.UsedModel = worked;
        }
        else
        {
            item.Status = ItemStatus.Error;
            item.Error = lastErr ?? "Failed";
        }
        // Matched by the task captured when the file was queued, so a result landing
        // after "Start new task" still updates the task it belongs to.
        try
        {
            Services.History.RecordResult(item.TaskId, item.Name, item.Id, result, result is null ? item.Error : null);
        }
        catch (Exception e)
        {
            // Never let a history write fail the whole batch (items would stay stuck on "Reading").
            Log.Error("history", $"Could not save {item.Name}: {e.Message}");
            Flash($"Could not save {item.Name} to history: {e.Message}", "error");
        }
        RefreshHistory();
    }

    [RelayCommand]
    private void RetryItem(QueueItemVm item)
    {
        item.Status = ItemStatus.Pending;
        item.Error = null;
        MaybeRun();
    }

    [RelayCommand]
    private void RemoveItem(QueueItemVm item) => Queue.Remove(item);

    [RelayCommand]
    private void CopyError(QueueItemVm item) => CopyText(item.Error ?? "", "Error copied to clipboard.");

    private void CopyText(string text, string done)
    {
        try
        {
            Clipboard.SetText(text);
            Flash(done);
        }
        catch (Exception)
        {
            Flash("Could not copy to clipboard.", "error");
        }
    }

    // ── results ──────────────────────────────────────────────────────────────
    private void AddRow(RowVm row)
    {
        row.Edited += OnRowEdited;
        _rows.RemoveAll(r => r.QueueId is not null && r.QueueId == row.QueueId);
        var at = _rows.FindIndex(r => r.Order > row.Order);
        if (at < 0) _rows.Add(row);
        else _rows.Insert(at, row);
        RefreshVisible();
    }

    private void OnRowEdited(RowVm row, string column, string value)
    {
        if (row.TaskId is { } t) Services.History.PatchRow(t, row.Rid, new Dictionary<string, string> { [column] = value });
    }

    /// <summary>
    /// Every row is classified by the model, so a batch can mix types: a tab per type
    /// appears only then. The active tab falls back to whichever type has rows.
    /// </summary>
    private void RefreshVisible()
    {
        InsuranceCount = _rows.Count(r => r.DocType == Fields.Insurance);
        FitnessCount = _rows.Count - InsuranceCount;
        HasMixedTypes = InsuranceCount > 0 && FitnessCount > 0;
        var type = HasMixedTypes ? ActiveType
            : InsuranceCount > 0 ? Fields.Insurance
            : FitnessCount > 0 ? Fields.VehicleFitness : Fields.Insurance;
        if (type != ActiveType) ActiveType = type; // rebuilds the columns
        VisibleRows.Clear();
        int n = 0;
        var q = SearchText.Trim();
        foreach (var r in _rows.Where(r => r.DocType == ActiveType &&
                     (q.Length == 0 || r.Row.Values.Values.Any(v => v?.Contains(q, StringComparison.OrdinalIgnoreCase) == true))))
        {
            r.Number = ++n;
            VisibleRows.Add(r);
        }
        RowCount = _rows.Count;
        OnPropertyChanged(nameof(HasRows));
        OnPropertyChanged(nameof(ShowCompactIntake));
        OnPropertyChanged(nameof(CanStartNewTask));
        OnPropertyChanged(nameof(CanCopy));
    }

    partial void OnActiveTypeChanged(string value)
    {
        OnPropertyChanged(nameof(HasCustomColumnOrder));
        ColumnsChanged?.Invoke();
        RefreshVisible();
    }

    [RelayCommand]
    private void ShowTab(string type) => ActiveType = type;

    /// <summary>The user dragged a column header: remember the order for this document type.</summary>
    public void SetColumnOrder(IReadOnlyList<string> columns)
    {
        var all = Services.ColumnOrder;
        all[ActiveType] = columns.ToList();
        Services.ColumnOrder = all;
        OnPropertyChanged(nameof(HasCustomColumnOrder));
    }

    [RelayCommand]
    private void ResetColumns()
    {
        var all = Services.ColumnOrder;
        all.Remove(ActiveType);
        Services.ColumnOrder = all;
        OnPropertyChanged(nameof(HasCustomColumnOrder));
        ColumnsChanged?.Invoke();
    }

    [RelayCommand]
    private void DeleteRow(RowVm row)
    {
        // Drop the file's card too, or a still-pending card would be extracted again.
        if (row.QueueId is { } q && Queue.FirstOrDefault(i => i.Id == q) is { } item) Queue.Remove(item);
        if (row.TaskId is { } t) Services.History.PatchRow(t, row.Rid, null);
        row.Edited -= OnRowEdited;
        _rows.Remove(row);
        RefreshVisible();
    }

    [RelayCommand]
    private void CopyAll()
    {
        if (_rows.Count == 0)
        {
            Flash("No results to copy.", "error");
            return;
        }
        // Only the active tab's rows share these columns.
        var cols = CurrentColumns.Where(c => c != Fields.SourceFile).ToList();
        CopyText(CellFormat.RowsToTsv(VisibleRows.Select(r => (IReadOnlyDictionary<string, string>)r.Row.Values), cols),
                 $"Copied {VisibleRows.Count} rows to clipboard.");
    }

    /// <summary>Clear the queue and table and start a fresh history entry on the next drop.</summary>
    [RelayCommand]
    private void StartNewTask()
    {
        Queue.Clear();
        foreach (var r in _rows) r.Edited -= OnRowEdited;
        _rows.Clear();
        LoadedTaskId = null;
        _currentTaskId = null;
        RefreshVisible();
    }

    public void RestoreTask(HistoryTask task)
    {
        // Opening a task replaces the queue; doing that mid-batch would drop in-flight results from view.
        if (Busy) { Flash("Wait for the current batch to finish first.", "error"); return; }
        StartNewTask();
        int i = 0;
        foreach (var hr in task.Rows)
        {
            var row = new RowVm(hr.Row.Clone(), hr.Rid, task.Id) { Order = i++ };
            row.Edited += OnRowEdited;
            _rows.Add(row);
        }
        LoadedTaskId = task.Id;
        RefreshVisible();
        RefreshHistory();
        ActiveNav = "extract";
        Flash($"Loaded {task.Rows.Count} result{(task.Rows.Count == 1 ? "" : "s")}" + (task.ErrorCount > 0 ? $" ({task.ErrorCount} failed)." : "."));
    }

    public void ClearHistory()
    {
        if (Busy) { Flash("Wait for the current batch to finish first.", "error"); return; }
        Services.History.Clear();
        StartNewTask();
        RefreshHistory();
    }

    /// <summary>Edits from the verify window: update the row and its history entry.</summary>
    public void ApplyEdits(RowVm row, IReadOnlyDictionary<string, string> edits)
    {
        var changed = edits.Where(kv => (row.Row.Values.GetValueOrDefault(kv.Key) ?? "") != kv.Value)
            .ToDictionary(kv => kv.Key, kv => kv.Value);
        if (changed.Count == 0) return;
        row.Apply(changed);
        if (row.TaskId is { } t) Services.History.PatchRow(t, row.Rid, changed);
    }

    /// <summary>Rows the verify window can step through: the active tab's rows that have a source PDF.</summary>
    public List<RowVm> PreviewableRows() => VisibleRows.Where(r => r.CanPreview).ToList();
}
