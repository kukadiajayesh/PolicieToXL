using System.Text.Json;
using PdfXl.Core.Extraction;
using PdfXl.Core.Usage;

namespace PdfXl.Core.Tests;

public class GeminiClientTests
{
    private const string Url = "https://gemini.test/v1beta";

    private static string Answer(string json, int tokens = 42) => JsonSerializer.Serialize(new
    {
        candidates = new[] { new { content = new { parts = new[] { new { text = json } } } } },
        usageMetadata = new { promptTokenCount = tokens },
    });

    private static (GeminiClient Client, FakeHandler Handler, GeminiUsage Usage) Make(Func<HttpRequestMessage, string, HttpResponseMessage> respond)
    {
        var handler = new FakeHandler(respond);
        var usage = new GeminiUsage(Path.Combine(TestSupport.TempDir(), "usage.json"));
        return (new GeminiClient(handler, usage, Url), handler, usage);
    }

    private static string SamplePdf => Path.Combine(TestSupport.RepoRoot, "PDFs", "Vehical Fitness", "GJ01TJ3092 AMIT BHAI PASSING AHEMDABAD .pdf");

    [Fact]
    public async Task GoodTextLayer_SendsTextPrompt_AndRecordsUsage()
    {
        var (client, handler, usage) = Make((_, _) => FakeHandler.Json(200, Answer("{\"Party Name\": \" Ravi \", \"Premium\": 1200}")));
        var row = await client.ExtractFieldsAsync("x.pdf", new string('a', 500), "gemini-2.5-flash", "KEY");

        Assert.Equal("Ravi", row["Party Name"]);
        Assert.Equal("1200", row["Premium"]);
        Assert.Equal("", row["Source File"]);
        var (req, body) = Assert.Single(handler.Calls);
        Assert.Equal($"{Url}/models/gemini-2.5-flash:generateContent", req.RequestUri!.ToString());
        Assert.Equal("KEY", req.Headers.GetValues("x-goog-api-key").Single());
        Assert.Contains("Document text:", body);
        Assert.DoesNotContain("inline_data", body);
        Assert.Equal(1, usage.Snapshot(["gemini-2.5-flash"]).Models["gemini-2.5-flash"].Used["rpd"]);
        Assert.Equal(42, usage.Snapshot(["gemini-2.5-flash"]).Models["gemini-2.5-flash"].Used["tpd"]);
    }

    [Fact]
    public async Task PoorTextLayer_SendsThePdfItself()
    {
        var (client, handler, _) = Make((_, _) => FakeHandler.Json(200, Answer("{\"Vehicle No\": \"GJ01TJ3092\"}")));
        var row = await client.ExtractFieldsAsync(SamplePdf, "short", "m", "KEY");
        Assert.Equal("GJ01TJ3092", row["Vehicle No"]);
        Assert.Contains("application/pdf", Assert.Single(handler.Calls).Body);
    }

    [Fact]
    public async Task EmptyTextAnswer_FallsBackToPdf()
    {
        var n = 0;
        var (client, handler, _) = Make((_, _) => FakeHandler.Json(200, Answer(n++ == 0 ? "{}" : "{\"Vehicle No\": \"V1\"}")));
        var row = await client.ExtractFieldsAsync(SamplePdf, new string('a', 500), "m", "KEY");
        Assert.Equal("V1", row["Vehicle No"]);
        Assert.Equal(2, handler.Calls.Count);
        Assert.Contains("application/pdf", handler.Calls[1].Body);
    }

    [Fact]
    public async Task RateLimit_IsRetryable_NamesTheLimit_AndLearnsIt()
    {
        var body = TestSupport.Fixture("python.json").GetProperty("rate_limit_body").GetRawText()
            .Replace("\"code\": 429", "\"code\": 429, \"message\": \"Quota exceeded\"");
        var (client, _, usage) = Make((_, _) => FakeHandler.Json(429, body));
        var e = await Assert.ThrowsAsync<GeminiException>(() => client.ExtractFromTextAsync("t", "gemini-2.5-pro", "KEY"));
        Assert.True(e.Retryable);
        Assert.Equal("Gemini rate limit hit (50 requests/day, 250,000 input tokens/minute) — wait a moment and retry: Quota exceeded", e.Message);
        var snap = usage.Snapshot(["gemini-2.5-pro"]).Models["gemini-2.5-pro"];
        Assert.Equal(50, snap.Limits["rpd"]);
        Assert.Equal(250000, snap.Limits["tpm"]);
        Assert.InRange(snap.RetryIn, 16, 17);
    }

    [Theory]
    [InlineData(404, true, "Unknown Gemini model 'm': gone")]
    [InlineData(503, true, "Gemini is temporarily unavailable (HTTP 503): gone")]
    [InlineData(403, false, "Gemini rejected the API key: gone")]
    [InlineData(400, false, "Gemini request failed: gone")]
    public async Task HttpErrors(int status, bool retryable, string message)
    {
        var (client, _, _) = Make((_, _) => FakeHandler.Json(status, "{\"error\": {\"message\": \"gone\"}}"));
        var e = await Assert.ThrowsAsync<GeminiException>(() => client.ExtractFromTextAsync("t", "m", "KEY"));
        Assert.Equal(retryable, e.Retryable);
        Assert.Equal(message, e.Message);
    }

    [Fact]
    public async Task BlockedPrompt_ExplainsWhy()
    {
        var (client, _, _) = Make((_, _) => FakeHandler.Json(200, "{\"promptFeedback\": {\"blockReason\": \"SAFETY\"}}"));
        var e = await Assert.ThrowsAsync<InvalidOperationException>(() => client.ExtractFromTextAsync("t", "m", "KEY"));
        Assert.Equal("Gemini returned no answer (blocked: SAFETY).", e.Message);
    }

    [Fact]
    public async Task Status_FiltersProbesSortsAndRecommends()
    {
        var models = JsonSerializer.Serialize(new
        {
            models = new object[]
            {
                new { name = "models/gemini-2.5-pro", supportedGenerationMethods = new[] { "generateContent" } },
                new { name = "models/gemini-2.5-flash", supportedGenerationMethods = new[] { "generateContent" } },
                new { name = "models/gemini-3-flash-preview", supportedGenerationMethods = new[] { "generateContent" } },
                new { name = "models/gemini-2.0-flash", supportedGenerationMethods = new[] { "generateContent" } },     // retired
                new { name = "models/gemini-2.5-flash-preview-tts", supportedGenerationMethods = new[] { "generateContent" } }, // not text
                new { name = "models/text-embedding-004", supportedGenerationMethods = new[] { "embedContent" } },
                new { name = "models/gemini-3-pro-preview", supportedGenerationMethods = new[] { "generateContent" } },   // 404 on probe
            },
        });
        var (client, _, _) = Make((req, _) =>
        {
            var u = req.RequestUri!.ToString();
            if (req.Method == HttpMethod.Get) return FakeHandler.Json(200, models);
            if (u.Contains("gemini-3-pro-preview")) return FakeHandler.Json(404, "{}");
            return FakeHandler.Json(200, Answer("1", 1));
        });
        var status = await client.GetStatusAsync("KEY");
        Assert.True(status.Ok);
        Assert.Equal(["gemini-2.5-flash", "gemini-3-flash-preview", "gemini-2.5-pro"], status.Models.Select(m => m.Name));
        Assert.Equal("gemini-3-flash-preview", status.Models.Single(m => m.Recommended).Name);
    }

    [Fact]
    public async Task Status_BadKey_ReportsGoogleMessage()
    {
        var (client, _, _) = Make((_, _) => FakeHandler.Json(400, "{\"error\": {\"message\": \"API key not valid.\"}}"));
        var status = await client.GetStatusAsync("BAD");
        Assert.False(status.Ok);
        Assert.Equal("API key not valid.", status.Error);
        Assert.Equal("No API key configured", (await client.GetStatusAsync("")).Error);
        Assert.Equal("API key contains invalid characters", (await client.GetStatusAsync("kéy")).Error);
    }
}
