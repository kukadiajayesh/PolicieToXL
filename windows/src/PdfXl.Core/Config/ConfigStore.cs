using System.Text.Json;
using System.Text.Json.Nodes;

namespace PdfXl.Core.Config;

/// <summary>Encrypts the API key at rest. The WPF app supplies DPAPI; tests and the CLI use <see cref="PlainSecretProtector"/>.</summary>
public interface ISecretProtector
{
    string Protect(string plain);
    string Unprotect(string protectedValue);
}

public sealed class PlainSecretProtector : ISecretProtector
{
    public string Protect(string plain) => plain;
    public string Unprotect(string protectedValue) => protectedValue;
}

public sealed record GeminiKeyInfo(bool KeySet, string Masked, string Source); // Source: "env" | "saved" | ""

/// <summary>
/// Small JSON settings file (port of config_store.py): the Gemini API key
/// (encrypted), folder-watch settings and UI preferences. Writes are atomic so
/// a crash or full disk can't truncate the file and lose the saved key.
/// </summary>
public sealed class ConfigStore
{
    public const string KeyGeminiApiKey = "gemini_api_key_protected";
    private const string LegacyKeyGeminiApiKey = "gemini_api_key";

    private readonly string _path;
    private readonly ISecretProtector _protector;
    private readonly object _gate = new();

    public ConfigStore(string path, ISecretProtector protector)
    {
        _path = path;
        _protector = protector;
    }

    public JsonObject Read()
    {
        lock (_gate) return ReadUnlocked();
    }

    private JsonObject ReadUnlocked()
    {
        try { return JsonNode.Parse(File.ReadAllText(_path)) as JsonObject ?? new JsonObject(); }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return new JsonObject(); }
    }

    /// <summary>Set (or drop, when null/empty/false) one entry.</summary>
    public void Write(string key, JsonNode? value)
    {
        lock (_gate)
        {
            var cfg = ReadUnlocked();
            if (IsEmpty(value)) cfg.Remove(key);
            else cfg[key] = value!.DeepClone();
            Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(_path))!);
            AppPaths.AtomicWrite(_path, cfg.ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
        }
    }

    private static bool IsEmpty(JsonNode? v) => v switch
    {
        null => true,
        JsonValue jv when jv.TryGetValue<string>(out var s) => s.Length == 0,
        JsonValue jv when jv.TryGetValue<bool>(out var b) => !b,
        JsonObject o => o.Count == 0,
        JsonArray a => a.Count == 0,
        _ => false,
    };

    public string GetString(string key) => Read()[key] is JsonValue v && v.TryGetValue<string>(out var s) ? s : "";
    public bool GetBool(string key) => Read()[key] is JsonValue v && v.TryGetValue<bool>(out var b) && b;

    public T? Get<T>(string key)
    {
        var node = Read()[key];
        if (node is null) return default;
        try { return node.Deserialize<T>(); }
        catch (JsonException) { return default; }
    }

    public void Set<T>(string key, T value) => Write(key, JsonSerializer.SerializeToNode(value));

    // ── Gemini API key — the env var wins, else the saved key ───────────────
    private static string EnvKey() =>
        Environment.GetEnvironmentVariable("GEMINI_API_KEY") is { Length: > 0 } k ? k
        : Environment.GetEnvironmentVariable("GOOGLE_API_KEY") ?? "";

    private string SavedKey()
    {
        var stored = GetString(KeyGeminiApiKey);
        if (stored.Length == 0) return "";
        try { return _protector.Unprotect(stored); }
        catch (Exception) { return ""; } // e.g. config copied from another Windows account
    }

    public string GeminiKey() => EnvKey() is { Length: > 0 } env ? env : SavedKey();

    public void SaveGeminiKey(string key) => Write(KeyGeminiApiKey, key.Length == 0 ? null : JsonValue.Create(_protector.Protect(key)));

    /// <summary>Describes the configured key for Settings — never the key itself.</summary>
    public GeminiKeyInfo GeminiKeyInfo()
    {
        var env = EnvKey();
        var key = env.Length > 0 ? env : SavedKey();
        if (key.Length == 0) return new GeminiKeyInfo(false, "", "");
        var masked = key.Length > 12 ? key[..4] + "…" + key[^4..] : "•••";
        return new GeminiKeyInfo(true, masked, env.Length > 0 ? "env" : "saved");
    }

    /// <summary>
    /// First run after upgrading from the Python build: bring over its settings
    /// (~/.pdfxl_config.json, plaintext key → encrypted) and usage counters.
    /// Only runs while there's no config file of our own yet.
    /// </summary>
    public bool ImportLegacy(string legacyConfigPath, string legacyUsagePath, string usagePath)
    {
        lock (_gate)
        {
            if (File.Exists(_path) || !File.Exists(legacyConfigPath)) return false;
        }
        JsonObject legacy;
        try { legacy = JsonNode.Parse(File.ReadAllText(legacyConfigPath)) as JsonObject ?? new JsonObject(); }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return false; }

        foreach (var (k, v) in legacy.ToList())
        {
            if (k == LegacyKeyGeminiApiKey)
            {
                if (v is JsonValue jv && jv.TryGetValue<string>(out var key) && key.Length > 0) SaveGeminiKey(key);
            }
            else if (k.StartsWith("watch_", StringComparison.Ordinal))
            {
                Write(k, v?.DeepClone());
            }
            // remote_password_* and anything else belonged to the web server — dropped.
        }
        try
        {
            if (File.Exists(legacyUsagePath) && !File.Exists(usagePath)) File.Copy(legacyUsagePath, usagePath);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        return true;
    }
}
