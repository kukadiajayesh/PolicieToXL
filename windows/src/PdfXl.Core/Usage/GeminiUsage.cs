using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace PdfXl.Core.Usage;

public sealed record RateLimitHit(string Model, string Kind, long Limit);

public sealed record ModelUsage(IReadOnlyDictionary<string, long> Used, IReadOnlyDictionary<string, long> Limits, int RetryIn);

public sealed record UsageSnapshot(string Day, IReadOnlyDictionary<string, ModelUsage> Models);

/// <summary>
/// Per-model Gemini usage and learned rate limits (port of gemini_usage.py).
///
/// Google reports neither the quota nor what's left of it, so usage is what
/// *this app* sent — requests and input tokens per model over the last 60 s and
/// since midnight Pacific (when Google resets daily quotas) — and limits are
/// learned from 429 QuotaFailure details. Daily counts and limits persist in
/// usage.json, in the same shape as the Python build's ~/.pdfxl_usage.json.
/// </summary>
public sealed class GeminiUsage
{
    public static GeminiUsage Shared { get; } = new(AppPaths.UsageFile);

    private readonly string _path;
    private readonly Func<DateTimeOffset> _now;
    private readonly object _gate = new();
    private readonly Dictionary<string, Queue<(double ts, long tokens)>> _minute = new();
    private JsonObject? _state;

    public GeminiUsage(string path, Func<DateTimeOffset>? clock = null)
    {
        _path = path;
        _now = clock ?? (() => DateTimeOffset.UtcNow);
    }

    private double Now => _now().ToUnixTimeMilliseconds() / 1000.0;

    private static readonly TimeZoneInfo Pacific = FindPacific();

    private static TimeZoneInfo FindPacific()
    {
        foreach (var id in new[] { "America/Los_Angeles", "Pacific Standard Time" })
        {
            try { return TimeZoneInfo.FindSystemTimeZoneById(id); }
            catch (Exception) { /* try the next id */ }
        }
        return TimeZoneInfo.CreateCustomTimeZone("PST", TimeSpan.FromHours(-8), "PST", "PST");
    }

    private string PacificDay() => TimeZoneInfo.ConvertTime(_now(), Pacific).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);

    private JsonObject State
    {
        get
        {
            if (_state is not null) return _state;
            JsonObject? loaded = null;
            try { loaded = JsonNode.Parse(File.ReadAllText(_path)) as JsonObject; }
            catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { }
            _state = loaded ?? new JsonObject();
            foreach (var k in new[] { "models", "limits", "retry_until" })
                if (_state[k] is not JsonObject) _state[k] = new JsonObject();
            if (_state["day"] is null) _state["day"] = PacificDay();
            return _state;
        }
    }

    private void RollDay()
    {
        var day = PacificDay();
        if ((string?)State["day"] != day)
        {
            State["day"] = day;
            State["models"] = new JsonObject();
        }
    }

    private void Save()
    {
        try { AppPaths.AtomicWrite(_path, State.ToJsonString()); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { } // best-effort
    }

    private void Trim(Queue<(double ts, long tokens)> q, double now)
    {
        while (q.Count > 0 && now - q.Peek().ts > 60) q.Dequeue();
    }

    /// <summary>Count one successful request to <paramref name="model"/>.</summary>
    public void Record(string model, long inputTokens)
    {
        var now = Now;
        lock (_gate)
        {
            RollDay();
            if (!_minute.TryGetValue(model, out var q)) _minute[model] = q = new();
            Trim(q, now);
            q.Enqueue((now, inputTokens));
            var models = (JsonObject)State["models"]!;
            if (models[model] is not JsonObject day) models[model] = day = new JsonObject { ["rpd"] = 0L, ["tpd"] = 0L };
            day["rpd"] = ((long?)day["rpd"] ?? 0) + 1;
            day["tpd"] = ((long?)day["tpd"] ?? 0) + inputTokens;
            Save();
        }
    }

    internal static string? LimitKind(string quotaId, string metric)
    {
        var s = $"{quotaId} {metric}".ToLowerInvariant();
        string? per = s.Contains("perday") || s.Contains("per_day") ? "d"
                    : s.Contains("perminute") || s.Contains("per_minute") ? "m" : null;
        if (per is null) return null;
        return (s.Contains("token") ? "t" : "r") + "p" + per; // rpm / rpd / tpm / tpd
    }

    /// <summary>Learn limits from a 429 body. Returns the violated limits, for the error message.</summary>
    public List<RateLimitHit> RecordRateLimit(string model, JsonElement errorBody)
    {
        var hits = new List<RateLimitHit>();
        double? retry = null;
        if (errorBody.ValueKind == JsonValueKind.Object && errorBody.TryGetProperty("error", out var err)
            && err.ValueKind == JsonValueKind.Object && err.TryGetProperty("details", out var details)
            && details.ValueKind == JsonValueKind.Array)
        {
            foreach (var d in details.EnumerateArray())
            {
                if (d.ValueKind != JsonValueKind.Object) continue;
                var t = Str(d, "@type");
                if (t.EndsWith("QuotaFailure", StringComparison.Ordinal) && d.TryGetProperty("violations", out var vs) && vs.ValueKind == JsonValueKind.Array)
                {
                    foreach (var v in vs.EnumerateArray())
                    {
                        if (v.ValueKind != JsonValueKind.Object) continue;
                        var kind = LimitKind(Str(v, "quotaId"), Str(v, "quotaMetric"));
                        var m = v.TryGetProperty("quotaDimensions", out var dims) && dims.ValueKind == JsonValueKind.Object
                            ? Str(dims, "model") : "";
                        if (m.Length == 0) m = model;
                        long value = 0;
                        if (v.TryGetProperty("quotaValue", out var qv))
                        {
                            if (qv.ValueKind == JsonValueKind.Number) qv.TryGetInt64(out value);
                            else if (qv.ValueKind == JsonValueKind.String) long.TryParse(qv.GetString(), NumberStyles.Integer, CultureInfo.InvariantCulture, out value);
                        }
                        if (kind is not null && value != 0) hits.Add(new RateLimitHit(m, kind, value));
                    }
                }
                else if (t.EndsWith("RetryInfo", StringComparison.Ordinal)
                         && double.TryParse(Str(d, "retryDelay").TrimEnd('s'), NumberStyles.Float, CultureInfo.InvariantCulture, out var r))
                {
                    retry = r;
                }
            }
        }
        lock (_gate)
        {
            var limits = (JsonObject)State["limits"]!;
            foreach (var h in hits)
            {
                if (limits[h.Model] is not JsonObject ml) limits[h.Model] = ml = new JsonObject();
                ml[h.Kind] = h.Limit;
            }
            if (retry is > 0) ((JsonObject)State["retry_until"]!)[model] = Now + retry.Value;
            if (hits.Count > 0 || retry is > 0) Save();
        }
        return hits;
    }

    private static string Str(JsonElement obj, string name) =>
        obj.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() ?? "" : "";

    /// <summary>Usage and known limits for each model, for the UI.</summary>
    public UsageSnapshot Snapshot(IEnumerable<string> models)
    {
        var now = Now;
        var outMap = new Dictionary<string, ModelUsage>();
        lock (_gate)
        {
            RollDay();
            foreach (var m in models)
            {
                long rpm = 0, tpm = 0;
                if (_minute.TryGetValue(m, out var q))
                {
                    Trim(q, now);
                    rpm = q.Count;
                    tpm = q.Sum(x => x.tokens);
                }
                var day = State["models"]![m] as JsonObject;
                var limits = new Dictionary<string, long>();
                if (State["limits"]![m] is JsonObject lim)
                    foreach (var (k, v) in lim) if (v is not null) limits[k] = (long)v;
                var until = (double?)State["retry_until"]![m] ?? 0;
                outMap[m] = new ModelUsage(
                    new Dictionary<string, long>
                    {
                        ["rpm"] = rpm, ["tpm"] = tpm,
                        ["rpd"] = (long?)day?["rpd"] ?? 0, ["tpd"] = (long?)day?["tpd"] ?? 0,
                    },
                    limits,
                    until > now ? (int)Math.Round(until - now) : 0);
            }
            return new UsageSnapshot((string)State["day"]!, outMap);
        }
    }

    /// <summary>Snapshot of every model with usage today or a learned limit.</summary>
    public UsageSnapshot SnapshotAll()
    {
        List<string> names;
        lock (_gate)
        {
            RollDay();
            names = ((JsonObject)State["models"]!).Select(p => p.Key)
                .Concat(((JsonObject)State["limits"]!).Select(p => p.Key))
                .Concat(_minute.Where(p => p.Value.Count > 0).Select(p => p.Key))
                .Distinct().OrderBy(n => n, StringComparer.Ordinal).ToList();
        }
        return Snapshot(names);
    }
}
