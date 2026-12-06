using System.Text.Json.Nodes;
using PdfXl.Core.Config;
using PdfXl.Core.History;
using PdfXl.Core.Preview;
using PdfXl.Core.Extraction;

namespace PdfXl.Core.Tests;

/// <summary>Reversible stand-in for DPAPI so tests can see the key isn't stored in plain text.</summary>
internal sealed class Rot13Protector : ISecretProtector
{
    private static string Rot(string s) => new(s.Select(c => c switch
    {
        >= 'a' and <= 'z' => (char)('a' + (c - 'a' + 13) % 26),
        >= 'A' and <= 'Z' => (char)('A' + (c - 'A' + 13) % 26),
        _ => c,
    }).ToArray());
    public string Protect(string plain) => "rot13:" + Rot(plain);
    public string Unprotect(string p) => Rot(p["rot13:".Length..]);
}

[Collection("env")] // touches GEMINI_API_KEY
public class ConfigStoreTests
{
    [Fact]
    public void ImportsLegacyConfig_EncryptsKey_DropsRemotePassword()
    {
        var dir = TestSupport.TempDir();
        File.WriteAllText(Path.Combine(dir, "legacy.json"), """
            {"gemini_api_key": "AIzaSyABCDEFGHIJKLMNOP", "watch_folder": "C:\\Scans", "watch_enabled": true,
             "watch_column_order": {"Insurance": ["Premium"]}, "remote_password_hash": "x"}
            """);
        File.WriteAllText(Path.Combine(dir, "legacy_usage.json"), "{\"day\": \"2026-12-01\"}");
        var store = new ConfigStore(Path.Combine(dir, "config.json"), new Rot13Protector());
        Environment.SetEnvironmentVariable("GEMINI_API_KEY", null);
        Environment.SetEnvironmentVariable("GOOGLE_API_KEY", null);

        Assert.True(store.ImportLegacy(Path.Combine(dir, "legacy.json"), Path.Combine(dir, "legacy_usage.json"), Path.Combine(dir, "usage.json")));
        Assert.Equal("AIzaSyABCDEFGHIJKLMNOP", store.GeminiKey());
        Assert.DoesNotContain("AIzaSyABCDEFGHIJKLMNOP", File.ReadAllText(Path.Combine(dir, "config.json")));
        Assert.Equal(@"C:\Scans", store.GetString("watch_folder"));
        Assert.True(store.GetBool("watch_enabled"));
        Assert.Null(store.Read()["remote_password_hash"]);
        Assert.True(File.Exists(Path.Combine(dir, "usage.json")));
        Assert.Equal(new GeminiKeyInfo(true, "AIza…MNOP", "saved"), store.GeminiKeyInfo());

        // Only once: our own config now exists.
        Assert.False(store.ImportLegacy(Path.Combine(dir, "legacy.json"), Path.Combine(dir, "legacy_usage.json"), Path.Combine(dir, "usage.json")));
    }

    [Fact]
    public void EnvKeyWins_AndEmptyValuesAreRemoved()
    {
        var dir = TestSupport.TempDir();
        var store = new ConfigStore(Path.Combine(dir, "config.json"), new PlainSecretProtector());
        store.SaveGeminiKey("saved-key-123456");
        Environment.SetEnvironmentVariable("GEMINI_API_KEY", "env-key-abcdefgh");
        try
        {
            Assert.Equal("env-key-abcdefgh", store.GeminiKey());
            Assert.Equal("env", store.GeminiKeyInfo().Source);
        }
        finally { Environment.SetEnvironmentVariable("GEMINI_API_KEY", null); }
        Assert.Equal("saved-key-123456", store.GeminiKey());
        Assert.Equal("•••", new ConfigStore(Path.Combine(dir, "c2.json"), new PlainSecretProtector()) is var s2 && SaveAndInfo(s2, "short") is var i ? i.Masked : "");
        store.SaveGeminiKey("");
        Assert.Equal(new GeminiKeyInfo(false, "", ""), store.GeminiKeyInfo());
        store.Write("watch_enabled", false);
        Assert.Null(store.Read()["watch_enabled"]);
    }

    private static GeminiKeyInfo SaveAndInfo(ConfigStore s, string key)
    {
        s.SaveGeminiKey(key);
        return s.GeminiKeyInfo();
    }
}

public class TaskHistoryTests
{
    [Fact]
    public void RecordPatchRemove_PersistAcrossInstances()
    {
        var path = Path.Combine(TestSupport.TempDir(), "history.json");
        long taskId;
        using (var h = new TaskHistoryStore(path))
        {
            var task = h.StartTask();
            taskId = task.Id;
            var row = new ExtractedRow { Values = new() { ["Party Name"] = "A" }, SourcePath = "/x/a.pdf" };
            row.Locations["Party Name"] = new FieldLocation(0, [1, 2, 3, 4]);
            h.RecordResult(taskId, "a.pdf", 11, row, null);
            h.RecordResult(taskId, "b.pdf", 12, null, "Boom");
            h.RecordResult(taskId, "c.pdf", 13, new ExtractedRow { Values = new() { ["Party Name"] = "C" } }, null);
            h.PatchRow(taskId, 11, new Dictionary<string, string> { ["Party Name"] = "A2" });
            h.PatchRow(taskId, 13, null);
        }
        using var reloaded = new TaskHistoryStore(path);
        var t = Assert.Single(reloaded.Tasks);
        Assert.Equal(taskId, t.Id);
        Assert.Equal(2, t.DoneCount);
        Assert.Equal(1, t.ErrorCount);
        Assert.Equal("Boom", Assert.Single(t.Errors).Message);
        var r = Assert.Single(t.Rows);
        Assert.Equal("A2", r.Row.Values["Party Name"]);
        Assert.Equal("/x/a.pdf", r.Row.SourcePath);
        Assert.Equal([1.0, 2, 3, 4], r.Row.Locations["Party Name"].Bbox);
    }

    [Fact]
    public void IdsAreUniqueAndIncreasing()
    {
        var ids = Enumerable.Range(0, 1000).Select(_ => TaskHistoryStore.NewId()).ToList();
        Assert.Equal(ids.Count, ids.Distinct().Count());
        Assert.Equal(ids.Order(), ids);
    }
}

public class DocPreviewTests
{
    private static string Pdf => Path.Combine(TestSupport.RepoRoot, "PDFs", "Insurance", "18-02-2026_policyDoc.pdf");

    private static (int W, int H) PngSize(byte[] png)
    {
        Assert.Equal(new byte[] { 0x89, 0x50, 0x4E, 0x47 }, png[..4]);
        int Be(int o) => (png[o] << 24) | (png[o + 1] << 16) | (png[o + 2] << 8) | png[o + 3];
        return (Be(16), Be(20));
    }

    [Fact]
    public void Crop_IsPaddedRegionAt3x()
    {
        var png = DocPreview.RenderCrop(Pdf, 0, [200, 300, 260, 312]);
        var (w, h) = PngSize(png);
        Assert.Equal((int)((260 + 70) * 3.0) - (int)((200 - 70) * 3.0), w);
        Assert.Equal((int)((312 + 26) * 3.0) - (int)((300 - 26) * 3.0), h);
    }

    [Fact]
    public void FullPage_WithHighlights()
    {
        var png = DocPreview.RenderPageWithHighlights(Pdf, 0, [new HighlightBox("a", 10, 10, 50, 20), new HighlightBox("b", 0, 0, 5, 5)], "a");
        var (w, h) = PngSize(png);
        Assert.InRange(w, 1000, 3000);
        Assert.InRange(h, 1000, 4000);
        Assert.True(DocPreview.PageCount(Pdf) >= 1);
    }

    [Fact]
    public void BadInput()
    {
        Assert.Throws<ArgumentException>(() => DocPreview.RenderCrop(Pdf, 0, [10, 10, 5, 20]));
        Assert.Throws<ArgumentOutOfRangeException>(() => DocPreview.RenderCrop(Pdf, 999, [10, 10, 20, 20]));
        Assert.Throws<FileNotFoundException>(() => DocPreview.RenderCrop("/nope/missing.pdf", 0, [10, 10, 20, 20]));
    }
}
