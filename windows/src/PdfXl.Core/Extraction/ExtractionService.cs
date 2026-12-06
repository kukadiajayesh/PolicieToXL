using PdfXl.Core.Config;
using PdfXl.Core.Logging;

namespace PdfXl.Core.Extraction;

/// <summary>
/// What the old Flask endpoints did, as in-process calls: extract one PDF (with
/// preview locations), the cached Gemini model list, and API-key management.
/// </summary>
public sealed class ExtractionService
{
    private static readonly TimeSpan StatusTtl = TimeSpan.FromSeconds(300);

    private readonly GeminiClient _gemini;
    private readonly ConfigStore _config;
    private readonly object _gate = new();
    private (string Key, DateTimeOffset At, GeminiStatus Status)? _statusCache;
    private List<string> _usableModels = [];

    public ExtractionService(GeminiClient gemini, ConfigStore config)
    {
        _gemini = gemini;
        _config = config;
    }

    public ConfigStore Config => _config;

    /// <summary>Usable models, best first — the folder watcher's fallback order.</summary>
    public IReadOnlyList<string> UsableModels
    {
        get { lock (_gate) return _usableModels.ToList(); }
    }

    /// <summary>
    /// Read, extract and locate one PDF. Exceptions carry a message fit for the UI;
    /// <see cref="GeminiException.Retryable"/> says whether another model may succeed.
    /// </summary>
    public async Task<ExtractedRow> ExtractAsync(string path, string model, CancellationToken ct = default)
    {
        var (text, pagesWords) = await Task.Run(() => DocumentReader.Read(path), ct).ConfigureAwait(false);
        var values = await ExtractValuesAsync(path, text, model, ct).ConfigureAwait(false);
        Dictionary<string, FieldLocation> locations;
        try
        {
            locations = FieldLocator.Locate(values, pagesWords.Cast<IReadOnlyList<PdfWord>>().ToList());
        }
        catch (Exception e) // preview is best-effort
        {
            Log.Warn("app", $"Field location failed for {Path.GetFileName(path)}: {e.Message}");
            locations = new();
        }
        return new ExtractedRow { Values = values, SourcePath = Path.GetFullPath(path), Locations = locations };
    }

    /// <summary>Folder-watcher extraction: no word boxes or previews (nothing shows them).</summary>
    public async Task<Dictionary<string, string>> ExtractForWatchAsync(string path, string model, CancellationToken ct = default)
    {
        var (text, _) = await Task.Run(() => DocumentReader.Read(path, wantWords: false), ct).ConfigureAwait(false);
        return await ExtractValuesAsync(path, text, model, ct).ConfigureAwait(false);
    }

    private async Task<Dictionary<string, string>> ExtractValuesAsync(string path, string text, string model, CancellationToken ct)
    {
        try
        {
            var row = await _gemini.ExtractFieldsAsync(path, text, model, _config.GeminiKey(), ct).ConfigureAwait(false);
            FieldNormalizer.CleanPolicyNo(row);
            row[Fields.SourceFile] = Path.GetFileName(path);
            return row;
        }
        catch (Exception e) when (e is not OperationCanceledException)
        {
            Log.Warn("app", $"Extraction failed for {Path.GetFileName(path)} ({(string.IsNullOrEmpty(model) ? "default model" : model)}): {e.Message}");
            throw;
        }
    }

    // ── model list (probing costs quota, so it's cached) ────────────────────
    private void Remember(string key, GeminiStatus status)
    {
        lock (_gate)
        {
            if (status.Ok)
            {
                _statusCache = (key, DateTimeOffset.UtcNow, status);
                _usableModels = status.Models.OrderBy(m => m.Recommended ? 0 : 1).Select(m => m.Name).ToList();
            }
            else
            {
                _statusCache = null;
            }
        }
    }

    public async Task<GeminiStatus> GetStatusAsync(bool refresh = false, CancellationToken ct = default)
    {
        var key = _config.GeminiKey();
        if (!refresh)
        {
            lock (_gate)
            {
                if (_statusCache is { } c && c.Key == key && DateTimeOffset.UtcNow - c.At < StatusTtl) return c.Status;
            }
        }
        var status = await _gemini.GetStatusAsync(key, ct).ConfigureAwait(false);
        Remember(key, status);
        return status;
    }

    /// <summary>Validate a key against Google and save it. Returns the status (with an error when it's rejected).</summary>
    public async Task<GeminiStatus> SaveKeyAsync(string input, CancellationToken ct = default)
    {
        // Copy/paste can smuggle in invisible unicode (nbsp, smart quotes, zero-width chars); real keys are ASCII.
        var key = new string((input ?? "").Where(c => c < 128).ToArray()).Trim();
        if (key.Length == 0) return GeminiStatus.Fail("Empty API key");
        var status = await _gemini.GetStatusAsync(key, ct).ConfigureAwait(false);
        if (!status.Ok) return status;
        try { _config.SaveGeminiKey(key); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return GeminiStatus.Fail($"Could not save key: {e.Message}");
        }
        // An env-var key still wins over the saved one; only cache what's in effect.
        if (_config.GeminiKey() == key) Remember(key, status);
        return status;
    }

    public void RemoveKey()
    {
        _config.SaveGeminiKey("");
        Remember("", GeminiStatus.Fail(""));
    }
}
