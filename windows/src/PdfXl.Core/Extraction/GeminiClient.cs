using System.Globalization;
using System.Net;
using System.Reflection;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using PdfXl.Core.Logging;
using PdfXl.Core.Usage;

namespace PdfXl.Core.Extraction;

public sealed record GeminiModelInfo(string Name, bool Vision, bool Recommended);

public sealed record GeminiStatus(bool Ok, string Error, IReadOnlyList<GeminiModelInfo> Models)
{
    public static GeminiStatus Fail(string error) => new(false, error, []);
}

/// <summary>
/// Gemini REST client: field extraction (text or the PDF itself) and the model
/// list with live probing. Port of _gemini_generate, extract_fields*, gemini_status.
/// </summary>
public sealed class GeminiClient
{
    private const string Source = "extract";
    public const long MaxPdfBytes = 20L * 1024 * 1024; // inline payload cap; larger PDFs go as page images
    public const int VisionMaxPages = 2;

    private static readonly string ExtractPrompt = LoadPrompt("extract.txt");
    private static readonly string VisionPrompt = LoadPrompt("vision.txt");

    private readonly HttpClient _http;
    private readonly GeminiUsage _usage;
    private readonly string _apiUrl;

    public TimeSpan Timeout { get; init; } = TimeSpan.FromSeconds(EnvInt("GEMINI_TIMEOUT", 120));
    public TimeSpan StatusTimeout { get; init; } = TimeSpan.FromSeconds(EnvInt("GEMINI_STATUS_TIMEOUT", 10));
    public TimeSpan ProbeTimeout { get; init; } = TimeSpan.FromSeconds(3.5);
    public int MaxChars { get; init; } = EnvInt("GEMINI_MAX_CHARS", 30000);

    public GeminiClient(HttpMessageHandler? handler = null, GeminiUsage? usage = null, string? apiUrl = null)
    {
        _http = handler is null ? new HttpClient() : new HttpClient(handler);
        _http.Timeout = System.Threading.Timeout.InfiniteTimeSpan; // per-request timeouts below
        _usage = usage ?? GeminiUsage.Shared;
        var env = Environment.GetEnvironmentVariable("GEMINI_API_URL");
        _apiUrl = (apiUrl ?? (string.IsNullOrEmpty(env) ? "https://generativelanguage.googleapis.com/v1beta" : env)).TrimEnd('/');
    }

    private static int EnvInt(string name, int fallback) =>
        int.TryParse(Environment.GetEnvironmentVariable(name), NumberStyles.Integer, CultureInfo.InvariantCulture, out var v) ? v : fallback;

    private static string LoadPrompt(string file)
    {
        var asm = Assembly.GetExecutingAssembly();
        var name = asm.GetManifestResourceNames().Single(n => n.EndsWith("Prompts." + file, StringComparison.Ordinal));
        using var s = asm.GetManifestResourceStream(name)!;
        using var r = new StreamReader(s, Encoding.UTF8);
        return r.ReadToEnd();
    }

    // ── extraction ──────────────────────────────────────────────────────────

    /// <summary>
    /// Extract one document's fields. A good text layer goes as a (cheap, fast)
    /// text prompt; a poor/scanned layer — or a text prompt that found nothing —
    /// sends the PDF itself.
    /// </summary>
    public async Task<Dictionary<string, string>> ExtractFieldsAsync(string pdfPath, string text, string? model, string apiKey, CancellationToken ct = default)
    {
        model = string.IsNullOrEmpty(model) ? GeminiModels.DefaultModel : model;
        if (!DocumentReader.IsTextPoor(text))
        {
            var row = await ExtractFromTextAsync(text, model, apiKey, ct).ConfigureAwait(false);
            if (Fields.LlmFields.Any(k => !string.IsNullOrEmpty(row.GetValueOrDefault(k)))) return row;
            Log.Warn(Source, $"Gemini text extraction found no fields for {Path.GetFileName(pdfPath)}; retrying with the PDF itself");
        }
        return await ExtractFromPdfAsync(pdfPath, model, apiKey, ct).ConfigureAwait(false);
    }

    public Task<Dictionary<string, string>> ExtractFromTextAsync(string text, string model, string apiKey, CancellationToken ct = default)
    {
        var t = text ?? "";
        var prompt = ExtractPrompt.Replace("{text}", t.Length > MaxChars ? t[..MaxChars] : t);
        Log.Info(Source, $"=== Gemini text extraction -> {model} ===");
        return GenerateAsync(new JsonArray(new JsonObject { ["text"] = prompt }), model, apiKey, ct);
    }

    /// <summary>Gemini reads PDFs natively, so send the file; oversized files go as ≤2 rendered pages.</summary>
    public async Task<Dictionary<string, string>> ExtractFromPdfAsync(string pdfPath, string model, string apiKey, CancellationToken ct = default)
    {
        long size;
        try { size = new FileInfo(pdfPath).Length; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            throw new InvalidOperationException($"Could not read {Path.GetFileName(pdfPath)}: {e.Message}", e);
        }
        var parts = new JsonArray(new JsonObject { ["text"] = VisionPrompt });
        if (size <= MaxPdfBytes)
        {
            var data = Convert.ToBase64String(await File.ReadAllBytesAsync(pdfPath, ct).ConfigureAwait(false));
            parts.Add(InlineData("application/pdf", data));
            Log.Info(Source, $"=== Gemini vision: whole PDF ({size / 1024.0:F1} KB) -> {model} ===");
        }
        else
        {
            var images = await Task.Run(() => PdfRender.PagesToJpegBase64(pdfPath, VisionMaxPages), ct).ConfigureAwait(false);
            if (images.Count == 0) throw new InvalidOperationException("No pages could be rendered from the PDF for vision extraction");
            foreach (var img in images) parts.Add(InlineData("image/jpeg", img));
            Log.Info(Source, $"=== Gemini vision: {images.Count} page image(s) -> {model} ===");
        }
        return await GenerateAsync(parts, model, apiKey, ct).ConfigureAwait(false);
    }

    private static JsonObject InlineData(string mime, string data) =>
        new() { ["inline_data"] = new JsonObject { ["mime_type"] = mime, ["data"] = data } };

    /// <summary>
    /// POST generateContent and return the normalised row. Every failure becomes
    /// an exception whose message the UI can show as-is.
    /// </summary>
    private async Task<Dictionary<string, string>> GenerateAsync(JsonArray parts, string model, string apiKey, CancellationToken ct)
    {
        if (string.IsNullOrEmpty(apiKey))
            throw new InvalidOperationException("No Gemini API key configured. Set GEMINI_API_KEY or save a key in Settings.");
        if (string.IsNullOrEmpty(model)) throw new ArgumentException("No Gemini model specified");
        var payload = new JsonObject
        {
            ["contents"] = new JsonArray(new JsonObject { ["parts"] = parts }),
            ["generationConfig"] = new JsonObject { ["temperature"] = 0, ["responseMimeType"] = "application/json" },
        };

        HttpResponseMessage r;
        string bodyText;
        using (var cts = CancellationTokenSource.CreateLinkedTokenSource(ct))
        {
            cts.CancelAfter(Timeout);
            try
            {
                r = await _http.SendAsync(Post($"{_apiUrl}/models/{model}:generateContent", payload, apiKey), cts.Token).ConfigureAwait(false);
                bodyText = await r.Content.ReadAsStringAsync(cts.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (!ct.IsCancellationRequested)
            {
                throw new GeminiException($"Gemini did not respond within {Timeout.TotalSeconds:0}s.", retryable: true);
            }
            catch (HttpRequestException e) when (e.StatusCode is null)
            {
                throw new GeminiException("Cannot reach the Gemini API. Check your internet connection.");
            }
        }

        using (r)
        {
            if (!r.IsSuccessStatusCode) throw HttpError(r.StatusCode, bodyText, model);
            JsonElement body;
            try { body = JsonDocument.Parse(bodyText).RootElement; }
            catch (JsonException) { throw new InvalidOperationException("Gemini returned a non-JSON response."); }
            _usage.Record(model, PromptTokens(body));

            string raw;
            try
            {
                var respParts = body.GetProperty("candidates")[0].GetProperty("content").GetProperty("parts");
                raw = string.Concat(respParts.EnumerateArray().Select(p =>
                    p.TryGetProperty("text", out var t) && t.ValueKind == JsonValueKind.String ? t.GetString() : ""));
            }
            catch (Exception e) when (e is KeyNotFoundException or IndexOutOfRangeException or InvalidOperationException)
            {
                // A blocked prompt has promptFeedback instead of candidates.
                var reason = body.TryGetProperty("promptFeedback", out var pf) && pf.ValueKind == JsonValueKind.Object
                             && pf.TryGetProperty("blockReason", out var br) ? br.ToString() : "";
                throw new InvalidOperationException($"Gemini returned no answer{(reason.Length > 0 ? $" (blocked: {reason})" : "")}.");
            }
            Log.Info(Source, $"=== Gemini response ===\n{raw}");
            return FieldNormalizer.Normalize(FieldNormalizer.ParseLlmJson(raw));
        }
    }

    private static readonly Dictionary<string, string> LimitNames = new()
    {
        ["rpm"] = "requests/minute", ["rpd"] = "requests/day", ["tpm"] = "input tokens/minute", ["tpd"] = "input tokens/day",
    };

    private GeminiException HttpError(HttpStatusCode status, string bodyText, string model)
    {
        var code = (int)status;
        JsonElement? body = null;
        string detail;
        try
        {
            body = JsonDocument.Parse(bodyText).RootElement;
            detail = body.Value.TryGetProperty("error", out var e) && e.ValueKind == JsonValueKind.Object
                     && e.TryGetProperty("message", out var m) ? m.ToString() : "";
        }
        catch (JsonException)
        {
            var t = (bodyText ?? "").Trim();
            detail = t.Length > 200 ? t[..200] : t;
        }
        if (detail.Length == 0) detail = $"{code} {status}";

        if (code is 401 or 403) return new GeminiException($"Gemini rejected the API key: {detail}");
        if (code == 404) return new GeminiException($"Unknown Gemini model '{model}': {detail}", retryable: true);
        if (code == 429)
        {
            var hits = body is { } b ? _usage.RecordRateLimit(model, b) : [];
            var which = string.Join(", ", hits.Select(h => $"{h.Limit.ToString("N0", CultureInfo.InvariantCulture)} {LimitNames[h.Kind]}"));
            return new GeminiException(
                $"Gemini rate limit hit{(which.Length > 0 ? $" ({which})" : "")} — wait a moment and retry: {detail}", retryable: true);
        }
        if (code >= 500)
            // "The model is overloaded" (503) and friends are transient and per-model.
            return new GeminiException($"Gemini is temporarily unavailable (HTTP {code}): {detail}", retryable: true);
        return new GeminiException($"Gemini request failed: {detail}");
    }

    private static long PromptTokens(JsonElement body) =>
        body.ValueKind == JsonValueKind.Object && body.TryGetProperty("usageMetadata", out var u) && u.ValueKind == JsonValueKind.Object
        && u.TryGetProperty("promptTokenCount", out var p) && p.TryGetInt64(out var n) ? n : 0;

    private static HttpRequestMessage Post(string url, JsonNode payload, string apiKey)
    {
        var req = new HttpRequestMessage(HttpMethod.Post, url)
        {
            Content = new StringContent(payload.ToJsonString(), Encoding.UTF8, "application/json"),
        };
        req.Headers.Add("x-goog-api-key", apiKey);
        return req;
    }

    // ── model list ──────────────────────────────────────────────────────────

    /// <summary>
    /// Usable models, each probed with a real 1-token request (it counts against
    /// quota, so callers cache the result). Also validates the key.
    /// </summary>
    public async Task<GeminiStatus> GetStatusAsync(string apiKey, CancellationToken ct = default)
    {
        if (string.IsNullOrEmpty(apiKey)) return GeminiStatus.Fail("No API key configured");
        if (apiKey.Any(c => c > 127 || char.IsControl(c))) return GeminiStatus.Fail("API key contains invalid characters");
        try
        {
            List<string> names = [];
            using (var cts = CancellationTokenSource.CreateLinkedTokenSource(ct))
            {
                cts.CancelAfter(StatusTimeout);
                using var req = new HttpRequestMessage(HttpMethod.Get, $"{_apiUrl}/models?pageSize=100");
                req.Headers.Add("x-goog-api-key", apiKey);
                using var r = await _http.SendAsync(req, cts.Token).ConfigureAwait(false);
                var text = await r.Content.ReadAsStringAsync(cts.Token).ConfigureAwait(false);
                if (!r.IsSuccessStatusCode)
                {
                    var detail = "";
                    try
                    {
                        var b = JsonDocument.Parse(text).RootElement;
                        if (b.TryGetProperty("error", out var e) && e.ValueKind == JsonValueKind.Object && e.TryGetProperty("message", out var m))
                            detail = m.ToString();
                    }
                    catch (JsonException) { }
                    return GeminiStatus.Fail(detail.Length > 0 ? detail : $"HTTP {(int)r.StatusCode}");
                }
                var body = JsonDocument.Parse(text).RootElement;
                if (body.TryGetProperty("models", out var models) && models.ValueKind == JsonValueKind.Array)
                {
                    foreach (var m in models.EnumerateArray())
                    {
                        var name = m.TryGetProperty("name", out var n) ? n.GetString() ?? "" : "";
                        if (name.StartsWith("models/", StringComparison.Ordinal)) name = name["models/".Length..];
                        if (!name.Contains("gemini", StringComparison.OrdinalIgnoreCase)) continue;
                        if (!(m.TryGetProperty("supportedGenerationMethods", out var sg) && sg.ValueKind == JsonValueKind.Array
                              && sg.EnumerateArray().Any(x => x.GetString() == "generateContent"))) continue;
                        if (!GeminiModels.IsUsable(name)) continue;
                        names.Add(name);
                    }
                }
            }

            using var gate = new SemaphoreSlim(10);
            var ok = await Task.WhenAll(names.Select(async n =>
            {
                await gate.WaitAsync(ct).ConfigureAwait(false);
                try { return await ProbeAsync(n, apiKey, ct).ConfigureAwait(false); }
                finally { gate.Release(); }
            })).ConfigureAwait(false);

            var working = GeminiModels.SortForDisplay(names.Where((_, i) => ok[i]));
            var rec = GeminiModels.Recommended(working);
            // Every current Gemini model is multimodal, hence Vision = true.
            return new GeminiStatus(true, "", working.Select(n => new GeminiModelInfo(n, true, n == rec)).ToList());
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            return GeminiStatus.Fail($"Gemini did not respond within {StatusTimeout.TotalSeconds:0}s.");
        }
        catch (HttpRequestException e)
        {
            return GeminiStatus.Fail(e.StatusCode is null ? "Cannot reach the Gemini API. Check your internet connection." : e.Message);
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException or FormatException)
        {
            return GeminiStatus.Fail(e.Message);
        }
    }

    private async Task<bool> ProbeAsync(string model, string apiKey, CancellationToken ct)
    {
        var payload = new JsonObject
        {
            ["contents"] = new JsonArray(new JsonObject { ["parts"] = new JsonArray(new JsonObject { ["text"] = "1" }) }),
            ["generationConfig"] = new JsonObject { ["maxOutputTokens"] = 1 },
        };
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(ProbeTimeout);
        try
        {
            using var r = await _http.SendAsync(Post($"{_apiUrl}/models/{model}:generateContent", payload, apiKey), cts.Token).ConfigureAwait(false);
            var text = await r.Content.ReadAsStringAsync(cts.Token).ConfigureAwait(false);
            // The probe is a real request: it counts against the quota too.
            if (r.IsSuccessStatusCode) _usage.Record(model, PromptTokens(JsonDocument.Parse(text).RootElement));
            else if ((int)r.StatusCode == 429) _usage.RecordRateLimit(model, JsonDocument.Parse(text).RootElement);
            return (int)r.StatusCode is not (404 or 503);
        }
        catch (Exception e) when (e is HttpRequestException or OperationCanceledException or JsonException)
        {
            if (ct.IsCancellationRequested) throw;
            return false;
        }
    }
}
