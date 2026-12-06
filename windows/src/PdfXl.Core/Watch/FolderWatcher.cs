using System.Text.Json;
using System.Text.Json.Nodes;
using ClosedXML.Excel;
using PdfXl.Core.Config;
using PdfXl.Core.Extraction;
using PdfXl.Core.Logging;

namespace PdfXl.Core.Watch;

public sealed record WatchSettings(string Folder, string Excel, bool Enabled, string Model, Dictionary<string, List<string>> ColumnOrder);

public sealed record WatchFailure(string Name, string Error);

public sealed record WatchEvent(DateTimeOffset Time, string Kind, string Name, string Detail, string Model);

public sealed record WatchStatus(
    WatchSettings Settings, bool Running, string? Current, string? CurrentModel, int Queued,
    IReadOnlyList<WatchFailure> Failed, int UnsavedRows, int PausedFor, string LastError,
    int ProcessedSession, IReadOnlyList<WatchEvent> Events);

/// <summary>
/// Watches a folder for PDFs, extracts each new one and appends it to an Excel
/// workbook — one file at a time, which keeps well inside Gemini rate limits.
/// Port of folder_watch.FolderWatcher.
///
/// A PDF counts as done once its file name is in a sheet's "Source File" column,
/// so the workbook itself is the record of what's been processed: delete a row
/// there and that PDF is extracted again. Rows go to one sheet per document type;
/// an existing sheet's header decides the column order (so reordering columns in
/// Excel is respected) and new sheets use the order last set in the app.
/// </summary>
public sealed class FolderWatcher
{
    public const string DefaultWorkbookName = "Extracted Policies.xlsx";
    private const string Source = "folder_watch";

    public delegate Task<Dictionary<string, string>> ExtractFn(string path, string model, CancellationToken ct);

    private readonly ExtractFn _extract;
    private readonly Func<IReadOnlyList<string>> _models;
    private readonly ConfigStore _config;
    private readonly Action<string, string> _notify;
    private readonly Func<DateTimeOffset> _clock;

    public TimeSpan PollInterval { get; init; } = TimeSpan.FromSeconds(5);
    public TimeSpan SettleTime { get; init; } = TimeSpan.FromSeconds(3);   // unchanged this long = finished copying
    public TimeSpan RateLimitPause { get; init; } = TimeSpan.FromSeconds(60);

    private readonly object _gate = new();
    private readonly SemaphoreSlim _flushGate = new(1, 1);  // one workbook writer at a time (watcher vs. quit)
    private readonly SemaphoreSlim _wake = new(0, int.MaxValue);
    private Task? _loop;
    private CancellationTokenSource? _stop;

    private readonly Dictionary<string, (long Size, DateTime Mtime, DateTimeOffset FirstSeen)> _seen = new();
    private readonly Dictionary<string, (DateTime Mtime, string Error)> _failed = new();
    private readonly List<(string Sheet, Dictionary<string, string> Row)> _pendingRows = new();
    private (string Excel, DateTime? Mtime, HashSet<string> Names)? _doneCache;
    private readonly LinkedList<WatchEvent> _events = new();
    private string? _current, _currentModel;
    private DateTimeOffset _pausedUntil = DateTimeOffset.MinValue;
    private string _lastError = "";
    private int _queueSize, _processedSession;

    public FolderWatcher(ExtractFn extract, Func<IReadOnlyList<string>> models, ConfigStore config,
                         Action<string, string>? notify = null, Func<DateTimeOffset>? clock = null)
    {
        _extract = extract;
        _models = models;
        _config = config;
        _notify = notify ?? ((_, _) => { });
        _clock = clock ?? (() => DateTimeOffset.Now);
    }

    private DateTimeOffset Now => _clock();

    public static string DefaultExcelPath(string folder) => Path.Combine(folder, DefaultWorkbookName);

    public static string ExpandUser(string p) =>
        p.StartsWith('~') ? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile) + p[1..] : p;

    // ── settings ────────────────────────────────────────────────────────────
    public WatchSettings Settings()
    {
        var c = _config.Read();
        var folder = Str(c, "watch_folder");
        var excel = Str(c, "watch_excel");
        if (excel.Length == 0 && folder.Length > 0) excel = DefaultExcelPath(folder);
        var enabled = c["watch_enabled"] is JsonValue v && v.TryGetValue<bool>(out var b) && b && folder.Length > 0;
        Dictionary<string, List<string>> order = new();
        try { order = c["watch_column_order"]?.Deserialize<Dictionary<string, List<string>>>() ?? new(); }
        catch (JsonException) { }
        return new WatchSettings(folder, excel, enabled, Str(c, "watch_model"), order);
    }

    private static string Str(JsonObject c, string key) => c[key] is JsonValue v && v.TryGetValue<string>(out var s) ? s : "";

    /// <summary>Change settings (null = leave as is). A new folder resets the workbook to that folder's default.</summary>
    public WatchStatus Configure(string? folder = null, string? excel = null, bool? enabled = null, string? model = null,
                                 Dictionary<string, List<string>>? columnOrder = null)
    {
        if (folder is not null && excel is null) _config.Write("watch_excel", null);
        if (folder is not null) _config.Write("watch_folder", folder);
        if (excel is not null) _config.Write("watch_excel", excel);
        if (enabled is not null) _config.Write("watch_enabled", enabled.Value);
        if (model is not null) _config.Write("watch_model", model);
        if (columnOrder is not null) _config.Set("watch_column_order", columnOrder);
        if (folder is not null || excel is not null)
        {
            lock (_gate)
            {
                _failed.Clear();
                _seen.Clear();
                _doneCache = null;
            }
        }
        Start();
        Wake();
        return Status();
    }

    public void RetryFailed()
    {
        lock (_gate)
        {
            _failed.Clear();
            _pausedUntil = DateTimeOffset.MinValue;
        }
        Wake();
    }

    private void Wake() => _wake.Release();

    // ── status for the UI ──────────────────────────────────────────────────
    public WatchStatus Status()
    {
        var s = Settings();
        lock (_gate)
        {
            return new WatchStatus(
                s, s.Enabled && _loop is { IsCompleted: false }, _current, _currentModel, _queueSize,
                _failed.OrderBy(p => p.Key, StringComparer.Ordinal).Select(p => new WatchFailure(p.Key, p.Value.Error)).ToList(),
                _pendingRows.Count, Math.Max(0, (int)Math.Round((_pausedUntil - Now).TotalSeconds)), _lastError,
                _processedSession, _events.Reverse().ToList());
        }
    }

    private void Event(string kind, string name, string detail = "", string model = "")
    {
        lock (_gate)
        {
            _events.AddLast(new WatchEvent(Now, kind, name, detail, model));
            while (_events.Count > 60) _events.RemoveFirst();
        }
    }

    // ── loop ────────────────────────────────────────────────────────────────
    public void Start()
    {
        lock (_gate)
        {
            if (_loop is { IsCompleted: false }) return;
            _stop = new CancellationTokenSource();
            var ct = _stop.Token;
            _loop = Task.Run(() => RunAsync(ct));
        }
    }

    /// <summary>Stop the loop (tests / app exit). Pending rows are kept; call <see cref="Flush"/> to save them.</summary>
    public async Task StopAsync()
    {
        Task? loop;
        lock (_gate)
        {
            _stop?.Cancel();
            loop = _loop;
        }
        if (loop is not null)
        {
            try { await loop.ConfigureAwait(false); } catch (OperationCanceledException) { }
        }
    }

    private async Task RunAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try { await TickAsync(ct).ConfigureAwait(false); }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { return; }
            catch (Exception e) // never let the watcher die
            {
                Log.Error(Source, $"Folder watch error: {e}");
                lock (_gate) _lastError = e.Message;
            }
            try { await _wake.WaitAsync(PollInterval, ct).ConfigureAwait(false); }
            catch (OperationCanceledException) { return; }
            while (_wake.CurrentCount > 0) _wake.Wait(0); // coalesce extra wake-ups
        }
    }

    /// <summary>One pass: flush pending rows, then extract every settled new PDF. Public for tests.</summary>
    public async Task TickAsync(CancellationToken ct = default)
    {
        var s = Settings();
        if (!s.Enabled)
        {
            lock (_gate) _queueSize = 0;
            return;
        }
        string folder = ExpandUser(s.Folder), excel = ExpandUser(s.Excel);
        if (!Directory.Exists(folder))
        {
            lock (_gate)
            {
                _lastError = $"Folder not found: {folder}";
                _queueSize = 0;
            }
            return;
        }

        FlushPending(excel, s.ColumnOrder);
        if (Now < _pausedUntil) return;

        var todo = ReadyFiles(folder, excel);
        lock (_gate)
        {
            _queueSize = todo.Count;
            if (_pendingRows.Count == 0) _lastError = "";
        }
        if (todo.Count == 0) return;
        var names = todo.Select(Path.GetFileName).ToList();
        _notify(todo.Count == 1 ? "New PDF found" : $"{todo.Count} new PDFs found",
                todo.Count == 1 ? $"Processing {names[0]}" : $"Processing {names[0]} and {todo.Count - 1} more");

        HashSet<string> failedBefore;
        lock (_gate) failedBefore = _failed.Keys.ToHashSet();
        int done = 0;
        foreach (var path in todo)
        {
            if (!Settings().Enabled) break;
            int before = _processedSession;
            if (!await ProcessAsync(path, excel, s, ct).ConfigureAwait(false))
            {
                _notify("Paused — rate limit", "Every Gemini model is rate-limited. Retrying in a minute.");
                break; // rate-limited on every model: pause, keep the rest queued
            }
            done += _processedSession - before;
            lock (_gate) _queueSize = Math.Max(0, _queueSize - 1);
        }
        List<string> failed;
        lock (_gate) failed = _failed.Keys.Where(n => !failedBefore.Contains(n) && names.Contains(n)).ToList();
        var book = Path.GetFileName(excel);
        if (done > 0 || failed.Count > 0)
        {
            string msg;
            if (done == 1 && failed.Count == 0 && todo.Count == 1) msg = $"{names[0]} added to {book}";
            else
            {
                msg = $"{done} PDF{(done != 1 ? "s" : "")} added to {book}";
                if (failed.Count > 0) msg += $" · {failed.Count} failed";
            }
            _notify(failed.Count == 0 ? "Finished" : "Finished with errors", msg);
        }
    }

    /// <summary>New PDFs that have finished copying and aren't in the workbook yet.</summary>
    private List<string> ReadyFiles(string folder, string excel)
    {
        var done = DoneNames(excel);
        var now = Now;
        var ready = new List<string>();
        var present = new HashSet<string>();
        IEnumerable<FileInfo> entries;
        try { entries = new DirectoryInfo(folder).EnumerateFiles().OrderBy(f => f.Name.ToLowerInvariant(), StringComparer.Ordinal).ToList(); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return ready; }
        foreach (var entry in entries)
        {
            if (!entry.Name.EndsWith(".pdf", StringComparison.OrdinalIgnoreCase) || entry.Name.StartsWith('.') || entry.Name.StartsWith("~$", StringComparison.Ordinal))
                continue;
            long size;
            DateTime mtime;
            try
            {
                entry.Refresh();
                if (!entry.Exists) continue;
                size = entry.Length;
                mtime = entry.LastWriteTimeUtc;
            }
            catch (IOException) { continue; } // deleted/renamed between listing and stat
            present.Add(entry.FullName);
            if (done.Contains(entry.Name)) continue;
            lock (_gate)
            {
                if (_failed.TryGetValue(entry.Name, out var f) && f.Mtime == mtime) continue; // wait for "Retry failed"
                if (!_seen.TryGetValue(entry.FullName, out var prev) || prev.Size != size || prev.Mtime != mtime)
                {
                    _seen[entry.FullName] = (size, mtime, now);
                    continue;
                }
                if (now - prev.FirstSeen >= SettleTime && now.UtcDateTime - mtime >= SettleTime) ready.Add(entry.FullName);
            }
        }
        lock (_gate)
            foreach (var gone in _seen.Keys.Where(p => !present.Contains(p)).ToList()) _seen.Remove(gone);
        return ready;
    }

    /// <summary>False when every model was rate-limited (pause and keep the queue).</summary>
    private async Task<bool> ProcessAsync(string path, string excel, WatchSettings s, CancellationToken ct)
    {
        var name = Path.GetFileName(path);
        var models = new[] { s.Model }.Concat(_models()).Where(m => !string.IsNullOrEmpty(m)).Distinct().ToList();
        if (models.Count == 0) models.Add("");
        string lastErr = "";
        bool retryable = false;
        foreach (var model in models)
        {
            lock (_gate)
            {
                _current = name;
                _currentModel = model.Length > 0 ? model : "default";
            }
            Dictionary<string, string> row;
            try
            {
                row = await _extract(path, model, ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
            catch (Exception e)
            {
                lastErr = e.Message;
                retryable = GeminiException.IsRetryable(e);
                if (retryable) continue;
                break;
            }
            lock (_gate)
            {
                _current = _currentModel = null;
                _failed.Remove(name);
                _processedSession++;
            }
            Append(excel, row, s.ColumnOrder);
            Event("done", name, row.GetValueOrDefault(Fields.DocumentType) ?? "", model);
            return true;
        }

        lock (_gate) _current = _currentModel = null;
        if (retryable)
        {
            lock (_gate)
            {
                _pausedUntil = Now + RateLimitPause;
                _lastError = "All models are rate-limited — pausing for a minute.";
            }
            Event("paused", name, lastErr);
            return false;
        }
        DateTime mtime;
        try { mtime = File.GetLastWriteTimeUtc(path); }
        catch (Exception) { mtime = DateTime.MinValue; }
        lock (_gate) _failed[name] = (mtime, lastErr.Length > 0 ? lastErr : "Failed");
        Event("error", name, lastErr);
        return true;
    }

    // ── workbook ────────────────────────────────────────────────────────────
    private HashSet<string> DoneNames(string excel)
    {
        DateTime? mtime = File.Exists(excel) ? File.GetLastWriteTimeUtc(excel) : null;
        HashSet<string> pending;
        lock (_gate)
        {
            pending = _pendingRows.Select(r => r.Row.GetValueOrDefault(Fields.SourceFile) ?? "").ToHashSet();
            if (_doneCache is { } dc && dc.Excel == excel && dc.Mtime == mtime) return dc.Names.Union(pending).ToHashSet();
        }
        var names = new HashSet<string>();
        if (mtime is not null)
        {
            try
            {
                using var stream = new FileStream(excel, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                using var wb = new XLWorkbook(stream);
                foreach (var ws in wb.Worksheets)
                {
                    var header = HeaderOf(ws);
                    var i = header.IndexOf(Fields.SourceFile);
                    if (i < 0) continue;
                    var last = ws.LastRowUsed()?.RowNumber() ?? 1;
                    for (int r = 2; r <= last; r++)
                    {
                        var v = ws.Cell(r, i + 1).GetFormattedString();
                        if (!string.IsNullOrEmpty(v)) names.Add(v);
                    }
                }
            }
            catch (Exception e) // unreadable workbook: don't redo everything
            {
                lock (_gate)
                {
                    _lastError = $"Could not read {Path.GetFileName(excel)}: {e.Message}";
                    return (_doneCache?.Names ?? []).Union(pending).ToHashSet();
                }
            }
        }
        lock (_gate) _doneCache = (excel, mtime, names);
        return names.Union(pending).ToHashSet();
    }

    private static List<string> HeaderOf(IXLWorksheet ws)
    {
        var lastCol = ws.Row(1).LastCellUsed()?.Address.ColumnNumber ?? 0;
        return Enumerable.Range(1, lastCol).Select(c => ws.Cell(1, c).GetFormattedString()).ToList();
    }

    private void Append(string excel, Dictionary<string, string> row, Dictionary<string, List<string>> columnOrder)
    {
        var clean = row.Where(p => !p.Key.StartsWith('_')).ToDictionary(p => p.Key, p => p.Value);
        var sheet = Fields.DocTypeOf(clean);
        lock (_gate) _pendingRows.Add((sheet, clean));
        FlushPending(excel, columnOrder);
    }

    /// <summary>Try to save rows still waiting for the workbook. Returns how many remain.</summary>
    public int Flush()
    {
        var s = Settings();
        if (s.Excel.Length > 0) FlushPending(ExpandUser(s.Excel), s.ColumnOrder);
        lock (_gate) return _pendingRows.Count;
    }

    private static bool IsLocked(Exception e) =>
        e is UnauthorizedAccessException
        || (e is IOException io && (io.HResult & 0xFFFF) is 32 or 33); // sharing / lock violation (open in Excel)

    private void FlushPending(string excel, Dictionary<string, List<string>> columnOrder)
    {
        _flushGate.Wait();
        try { FlushPendingLocked(excel, columnOrder); }
        finally { _flushGate.Release(); }
    }

    private void FlushPendingLocked(string excel, Dictionary<string, List<string>> columnOrder)
    {
        List<(string Sheet, Dictionary<string, string> Row)> rows;
        lock (_gate) rows = _pendingRows.ToList();
        if (rows.Count == 0) return;
        var tmp = excel + ".tmp.xlsx";
        // ClosedXML reads the source stream again on SaveAs, so it must outlive the
        // workbook. A copy in memory does, and doesn't hold the file open meanwhile.
        using var source = new MemoryStream();
        try
        {
            XLWorkbook wb;
            if (File.Exists(excel))
            {
                using (var file = new FileStream(excel, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
                    file.CopyTo(source);
                source.Position = 0;
                wb = new XLWorkbook(source);
            }
            else
            {
                Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(excel))!);
                wb = new XLWorkbook();
            }
            using (wb)
            {
                foreach (var (sheet, row) in rows)
                {
                    if (!wb.TryGetWorksheet(sheet, out var ws)) ws = wb.AddWorksheet(sheet);
                    var header = HeaderOf(ws);
                    if (!header.Any(h => h.Length > 0))
                    {
                        header = Fields.ApplyOrder(Fields.ColumnsFor(sheet), columnOrder.GetValueOrDefault(sheet));
                        for (int i = 0; i < header.Count; i++) ws.Cell(1, i + 1).Value = header[i];
                    }
                    var r = (ws.LastRowUsed()?.RowNumber() ?? 0) + 1;
                    for (int i = 0; i < header.Count; i++)
                    {
                        // Always a text value: extracted strings come from untrusted
                        // PDFs and "=..." must never become a live formula.
                        var value = header[i].Length > 0 ? row.GetValueOrDefault(header[i]) ?? "" : "";
                        ws.Cell(r, i + 1).Value = value;
                    }
                }
                wb.SaveAs(tmp);
            }
            File.Move(tmp, excel, overwrite: true);
        }
        catch (Exception e) when (IsLocked(e))
        {
            lock (_gate)
                _lastError = $"{Path.GetFileName(excel)} is open in another program — {rows.Count} row(s) will be saved once it's closed.";
            return;
        }
        catch (Exception e)
        {
            lock (_gate) _lastError = $"Could not save {Path.GetFileName(excel)}: {e.Message}";
            return;
        }
        finally
        {
            try { if (File.Exists(tmp)) File.Delete(tmp); } catch (IOException) { }
        }
        lock (_gate)
        {
            _pendingRows.RemoveRange(0, rows.Count);
            _doneCache = null;
            if (_lastError.EndsWith("once it's closed.", StringComparison.Ordinal)) _lastError = "";
        }
    }
}
