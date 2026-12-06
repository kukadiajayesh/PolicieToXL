using CommunityToolkit.Mvvm.ComponentModel;
using PdfXl.Core;
using PdfXl.Core.Formatting;

namespace PdfXl.App.ViewModels;

public enum ItemStatus { Pending, Reading, Done, Error }

/// <summary>One dropped PDF in the queue (a "file box" in the web UI).</summary>
public sealed partial class QueueItemVm : ObservableObject
{
    public required long Id { get; init; }
    public required string Name { get; init; }
    public required string Path { get; init; }
    public required long TaskId { get; init; }

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(StatusLabel), nameof(ModelLine), nameof(IsError), nameof(IsReading))]
    private ItemStatus _status = ItemStatus.Pending;

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(HasError))]
    private string? _error;

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(ModelLine))]
    private string? _usedModel;

    public string StatusLabel => Status switch
    {
        ItemStatus.Pending => "Pending",
        ItemStatus.Reading => "Reading…",
        ItemStatus.Done => "Done",
        _ => "Error",
    };

    public bool IsError => Status == ItemStatus.Error;
    public bool IsReading => Status == ItemStatus.Reading;
    public bool HasError => !string.IsNullOrEmpty(Error);

    public string? ModelLine => string.IsNullOrEmpty(UsedModel) || Status == ItemStatus.Pending ? null
        : (Status == ItemStatus.Reading ? "Running: " : Status == ItemStatus.Error ? "Failed on: " : "Model: ") + UsedModel;
}

/// <summary>One editable grid cell. Shows the formatted value; an edit stores exactly what was typed (as the web UI did).</summary>
public sealed partial class CellVm(RowVm row, string column) : ObservableObject
{
    public string Column { get; } = column;

    public string Raw => row.Row.Values.GetValueOrDefault(Column) ?? "";

    public bool HasLocation => row.Row.SourcePath is not null && row.Row.Locations.ContainsKey(Column);

    public string Display
    {
        get => CellFormat.Display(Column, Raw);
        set
        {
            // Policy numbers are stored space-free so what's copied matches what's shown.
            var next = Column == "Policy No." ? CellFormat.FormatPolicyNo(value) : value ?? "";
            if (next == Raw) return;
            row.Row.Values[Column] = next;
            OnPropertyChanged();
            row.NotifyEdited(Column, next);
        }
    }

    public void Refresh() => OnPropertyChanged(nameof(Display));
}

/// <summary>One result row. Cells are positional over <see cref="AllColumns"/> so grid bindings are plain indexes.</summary>
public sealed partial class RowVm : ObservableObject
{
    public static readonly IReadOnlyList<string> AllColumns = [.. Fields.LlmFields, Fields.SourceFile];

    private static readonly Dictionary<string, int> Index =
        AllColumns.Select((c, i) => (c, i)).ToDictionary(x => x.c, x => x.i);

    public static int IndexOf(string column) => Index.TryGetValue(column, out var i) ? i : -1;

    public long Rid { get; }
    public long? TaskId { get; }
    /// <summary>The queue item that produced it (live extraction only).</summary>
    public long? QueueId { get; init; }
    public int Order { get; init; }
    public ExtractedRow Row { get; }
    public IReadOnlyList<CellVm> Cells { get; }

    [ObservableProperty] private int _number;

    /// <summary>(row, column, new value) after the user edits a cell.</summary>
    public event Action<RowVm, string, string>? Edited;

    public RowVm(ExtractedRow row, long rid, long? taskId)
    {
        Row = row;
        Rid = rid;
        TaskId = taskId;
        Cells = AllColumns.Select(c => new CellVm(this, c)).ToList();
    }

    public string DocType => Row.DocType;
    public string SourceFile => Row.Values.GetValueOrDefault(Fields.SourceFile) ?? "";
    public bool CanPreview => Row.SourcePath is not null;

    public CellVm Cell(string column) => Cells[IndexOf(column)];

    internal void NotifyEdited(string column, string value) => Edited?.Invoke(this, column, value);

    /// <summary>Apply several edits at once (verify window) and refresh the cells.</summary>
    public void Apply(IReadOnlyDictionary<string, string> edits)
    {
        foreach (var (k, v) in edits) Row.Values[k] = v;
        foreach (var c in Cells) c.Refresh();
    }
}

/// <summary>A Gemini model in the dropdown, with today's usage badge.</summary>
public sealed partial class ModelItemVm(string name, bool recommended) : ObservableObject
{
    public string Name { get; } = name;
    public bool Recommended { get; } = recommended;

    [ObservableProperty] private string _badgeText = "";
    /// <summary>"" | "low" | "out"</summary>
    [ObservableProperty] private string _badgeKind = "";

    public bool HasBadge => BadgeText.Length > 0;
    partial void OnBadgeTextChanged(string value) => OnPropertyChanged(nameof(HasBadge));
}

public sealed record WatchEventVm(string Kind, string Time, string Name, string Detail);
