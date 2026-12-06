using System.Text.Json;
using System.Text.Json.Serialization;

namespace PdfXl.Core.History;

public sealed class HistoryError
{
    public string Name { get; set; } = "";
    public string Message { get; set; } = "";
}

public sealed class HistoryRow
{
    /// <summary>Stable row id, so edits made in the table can find the saved row.</summary>
    public long Rid { get; set; }
    public ExtractedRow Row { get; set; } = new();
}

/// <summary>One batch of uploads: everything dropped between two "Start new task" clicks.</summary>
public sealed class HistoryTask
{
    public long Id { get; set; }
    public DateTimeOffset Timestamp { get; set; }
    public List<HistoryRow> Rows { get; set; } = [];
    public int DoneCount { get; set; }
    public int ErrorCount { get; set; }
    public List<HistoryError> Errors { get; set; } = [];
}

/// <summary>
/// Task history (App.jsx's pdfxl_task_history), saved to history.json. Unlike the
/// browser build, rows keep their source path and field locations, so a
/// restored task's previews still work as long as the PDFs are where they were.
/// Saves are debounced: cell edits change history on every keystroke.
/// </summary>
public sealed class TaskHistoryStore : IDisposable
{
    public const int Limit = 300;

    private static readonly JsonSerializerOptions Json = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    };

    private readonly string _path;
    private readonly object _gate = new();
    private readonly Timer _saveTimer;
    private List<HistoryTask> _tasks;
    private static long _lastId;

    public event Action? Changed;

    public TaskHistoryStore(string path)
    {
        _path = path;
        _tasks = Load(path);
        _saveTimer = new Timer(_ => SaveNow(), null, Timeout.Infinite, Timeout.Infinite);
    }

    /// <summary>Clock-seeded ids never repeat across runs (a restarted counter would collide with saved tasks).</summary>
    public static long NewId()
    {
        var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        while (true)
        {
            var last = Interlocked.Read(ref _lastId);
            var next = Math.Max(last + 1, now);
            if (Interlocked.CompareExchange(ref _lastId, next, last) == last) return next;
        }
    }

    private static List<HistoryTask> Load(string path)
    {
        try { return JsonSerializer.Deserialize<List<HistoryTask>>(File.ReadAllText(path), Json) ?? []; }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return []; }
    }

    /// <summary>Oldest first, like the stored list.</summary>
    public IReadOnlyList<HistoryTask> Tasks
    {
        get { lock (_gate) return _tasks.ToList(); }
    }

    public HistoryTask? Find(long id)
    {
        lock (_gate) return _tasks.FirstOrDefault(t => t.Id == id);
    }

    public HistoryTask StartTask()
    {
        var task = new HistoryTask { Id = NewId(), Timestamp = DateTimeOffset.Now };
        Mutate(list =>
        {
            list.Add(task);
            if (list.Count > Limit) list.RemoveRange(0, list.Count - Limit);
        });
        return task;
    }

    /// <summary>Fold one file's outcome into its task: a result row, or an error.</summary>
    public void RecordResult(long taskId, string fileName, long rid, ExtractedRow? row, string? error)
    {
        Mutate(list =>
        {
            var t = list.FirstOrDefault(x => x.Id == taskId);
            if (t is null) return;
            if (row is not null)
            {
                t.Rows.Add(new HistoryRow { Rid = rid, Row = row.Clone() });
                t.DoneCount++;
            }
            else
            {
                t.ErrorCount++;
                t.Errors.Add(new HistoryError { Name = fileName, Message = error ?? "Failed" });
            }
        });
    }

    /// <summary>Write a table edit back to the saved row; <paramref name="patch"/> null removes the row.</summary>
    public void PatchRow(long taskId, long rid, IReadOnlyDictionary<string, string>? patch)
    {
        Mutate(list =>
        {
            var t = list.FirstOrDefault(x => x.Id == taskId);
            if (t is null) return;
            if (patch is null)
            {
                t.Rows.RemoveAll(r => r.Rid == rid);
                return;
            }
            var hr = t.Rows.FirstOrDefault(r => r.Rid == rid);
            if (hr is null) return;
            foreach (var (k, v) in patch) hr.Row.Values[k] = v;
        });
    }

    public void Clear() => Mutate(list => list.Clear());

    private void Mutate(Action<List<HistoryTask>> change)
    {
        lock (_gate) change(_tasks);
        _saveTimer.Change(400, Timeout.Infinite);
        Changed?.Invoke();
    }

    /// <summary>Persist immediately (also called on exit).</summary>
    public void SaveNow()
    {
        string json;
        lock (_gate) json = JsonSerializer.Serialize(_tasks, Json);
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(_path))!);
            AppPaths.AtomicWrite(_path, json);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            Logging.Log.Warn("history", $"Could not save task history: {e.Message}");
        }
    }

    public void Dispose()
    {
        _saveTimer.Dispose();
        SaveNow();
    }
}
