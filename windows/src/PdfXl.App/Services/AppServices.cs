using PdfXl.Core;
using PdfXl.Core.Config;
using PdfXl.Core.Extraction;
using PdfXl.Core.History;
using PdfXl.Core.Usage;
using PdfXl.Core.Watch;

namespace PdfXl.App.Services;

/// <summary>Everything the windows share: settings, Gemini, the folder watcher and task history.</summary>
public sealed class AppServices : IDisposable
{
    public ConfigStore Config { get; }
    public GeminiUsage Usage { get; }
    public ExtractionService Extraction { get; }
    public FolderWatcher Watcher { get; }
    public TaskHistoryStore History { get; }

    /// <summary>Set by the tray once it exists; the watcher reports through it.</summary>
    public Action<string, string> Notify { get; set; } = (_, _) => { };

    public AppServices()
    {
        Config = new ConfigStore(AppPaths.ConfigFile, new DpapiProtector());
        if (Config.ImportLegacy(AppPaths.LegacyConfigFile, AppPaths.LegacyUsageFile, AppPaths.UsageFile))
            PdfXl.Core.Logging.Log.Info("app", "Imported settings from the previous version.");
        Usage = GeminiUsage.Shared;
        Extraction = new ExtractionService(new GeminiClient(usage: Usage), Config);
        Watcher = new FolderWatcher(
            (path, model, ct) => Extraction.ExtractForWatchAsync(path, model, ct),
            () => Extraction.UsableModels,
            Config,
            (title, message) => { if (NotifyEnabled) Notify(title, message); });
        History = new TaskHistoryStore(AppPaths.HistoryFile);
    }

    // ── UI preferences (were localStorage in the web build) ────────────────
    public string Theme
    {
        get => Config.GetString("ui_theme") is { Length: > 0 } t ? t : "system";
        set => Config.Write("ui_theme", value);
    }

    public string Backdrop
    {
        get => Config.GetString("ui_backdrop") is { Length: > 0 } b ? b : "mica";
        set => Config.Write("ui_backdrop", value);
    }

    public string Accent
    {
        get => Config.GetString("ui_accent") is { Length: > 0 } a ? a : "blue";
        set => Config.Write("ui_accent", value);
    }

    /// <summary>Whether the folder watcher raises a Windows notification for each added file.</summary>
    public bool NotifyEnabled
    {
        get => Config.Get<bool?>("ui_notify") ?? true;
        set => Config.Set("ui_notify", value);
    }

    public int Concurrency
    {
        get => Math.Clamp(Config.Get<int?>("ui_concurrency") ?? 5, 1, 100);
        set => Config.Set("ui_concurrency", Math.Clamp(value, 1, 100));
    }

    public bool DevOptions
    {
        get => Config.GetBool("ui_dev_options");
        set => Config.Write("ui_dev_options", value);
    }

    /// <summary>Column order per document type. Shared with the folder watcher's new sheets.</summary>
    public Dictionary<string, List<string>> ColumnOrder
    {
        get => Config.Get<Dictionary<string, List<string>>>("watch_column_order") ?? new();
        set => Config.Set("watch_column_order", value);
    }

    public void Dispose()
    {
        var unsaved = Watcher.Flush(); // rows waiting for a locked workbook get one last chance
        if (unsaved > 0) PdfXl.Core.Logging.Log.Warn("app", $"Quitting with {unsaved} extracted row(s) not saved to the workbook.");
        Watcher.StopAsync().Wait(TimeSpan.FromSeconds(3));
        History.Dispose();
    }
}
