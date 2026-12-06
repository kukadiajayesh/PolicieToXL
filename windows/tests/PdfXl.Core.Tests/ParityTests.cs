using System.Text.Json;
using PdfXl.Core.Extraction;
using PdfXl.Core.Formatting;
using PdfXl.Core.Usage;

namespace PdfXl.Core.Tests;

/// <summary>C# output vs. the Python/JS app's, from fixtures made by windows/tools/make_*fixtures*.</summary>
public class ParityTests
{
    private static readonly JsonElement Py = TestSupport.Fixture("python.json");
    private static readonly JsonElement Js = TestSupport.Fixture("js_format.json");

    public static TheoryData<string> Documents()
    {
        var data = new TheoryData<string>();
        foreach (var d in Py.GetProperty("documents").EnumerateArray()) data.Add(d.GetProperty("path").GetString()!);
        return data;
    }

    private static JsonElement Doc(string path) =>
        Py.GetProperty("documents").EnumerateArray().First(d => d.GetProperty("path").GetString() == path);

    [Theory]
    [MemberData(nameof(Documents))]
    public void ReadDocument_MatchesPdfplumber(string relPath)
    {
        var doc = Doc(relPath);
        var (text, pages) = DocumentReader.Read(Path.Combine(TestSupport.RepoRoot, relPath));
        Assert.Equal(doc.GetProperty("pages").GetInt32(), pages.Count);
        Assert.Equal(doc.GetProperty("text_poor").GetBoolean(), DocumentReader.IsTextPoor(text));
        // Different PDF libraries lay text out differently; the amount of text should still agree closely.
        var expected = doc.GetProperty("text_chars").GetInt32();
        Assert.InRange(text.Trim().Length, expected * 0.8, expected * 1.25);
    }

    [Theory]
    [MemberData(nameof(Documents))]
    public void LocateFields_MatchesPdfplumber(string relPath)
    {
        var doc = Doc(relPath);
        var targets = doc.GetProperty("targets").EnumerateObject().ToDictionary(p => p.Name, p => p.Value.GetString()!);
        var (_, pages) = DocumentReader.Read(Path.Combine(TestSupport.RepoRoot, relPath));
        var found = FieldLocator.Locate(targets, pages.Cast<IReadOnlyList<PdfWord>>().ToList());

        foreach (var exp in doc.GetProperty("locations").EnumerateObject())
        {
            Assert.True(found.ContainsKey(exp.Name), $"{exp.Name} ('{targets[exp.Name]}') not located");
            var got = found[exp.Name];
            Assert.Equal(exp.Value.GetProperty("page").GetInt32(), got.Page);
            var bbox = exp.Value.GetProperty("bbox").EnumerateArray().Select(v => v.GetDouble()).ToArray();
            for (int i = 0; i < 4; i++)
                Assert.True(Math.Abs(bbox[i] - got.Bbox[i]) <= 4.0,
                    $"{exp.Name} bbox[{i}]: python {bbox[i]:F1} vs C# {got.Bbox[i]:F1}");
        }
    }

    [Fact]
    public void LlmJson_ParseAndNormalize()
    {
        foreach (var c in Py.GetProperty("llm_json").EnumerateArray())
        {
            var raw = c.GetProperty("raw").GetString();
            var parsed = FieldNormalizer.ParseLlmJson(raw);
            Assert.Equal(c.GetProperty("parsed").EnumerateObject().Select(p => p.Name).Order(), parsed.Keys.Order());
            var normalized = FieldNormalizer.Normalize(parsed);
            foreach (var p in c.GetProperty("normalized").EnumerateObject())
                Assert.Equal(p.Value.GetString(), normalized[p.Name]);
            Assert.Equal(c.GetProperty("normalized").EnumerateObject().Count(), normalized.Count);
        }
    }

    [Fact]
    public void RecommendedModel()
    {
        foreach (var c in Py.GetProperty("recommended").EnumerateArray())
        {
            var names = c.GetProperty("names").EnumerateArray().Select(n => n.GetString()!).ToList();
            Assert.Equal(c.GetProperty("expected").GetString(), GeminiModels.Recommended(names));
        }
    }

    [Fact]
    public void UsableModels()
    {
        foreach (var p in Py.GetProperty("usable").EnumerateObject())
            Assert.True(p.Value.GetBoolean() == GeminiModels.IsUsable(p.Name), p.Name);
    }

    [Fact]
    public void LimitKinds()
    {
        foreach (var c in Py.GetProperty("limit_kind").EnumerateArray())
        {
            var exp = c.GetProperty("expected");
            Assert.Equal(exp.ValueKind == JsonValueKind.Null ? null : exp.GetString(),
                GeminiUsage.LimitKind(c.GetProperty("quota_id").GetString()!, c.GetProperty("metric").GetString()!));
        }
    }

    [Fact]
    public void CellDisplay_MatchesApp()
    {
        foreach (var c in Js.GetProperty("display").EnumerateArray())
        {
            var col = c.GetProperty("col").GetString()!;
            var raw = c.GetProperty("raw").GetString()!;
            Assert.True(c.GetProperty("expected").GetString() == CellFormat.Display(col, raw),
                $"{col} '{raw}': expected '{c.GetProperty("expected").GetString()}', got '{CellFormat.Display(col, raw)}'");
        }
    }

    [Fact]
    public void Tsv_MatchesApp()
    {
        var t = Js.GetProperty("tsv");
        var rows = t.GetProperty("rows").EnumerateArray()
            .Select(r => (IReadOnlyDictionary<string, string>)r.EnumerateObject().ToDictionary(p => p.Name, p => p.Value.GetString()!)).ToList();
        var cols = t.GetProperty("cols").EnumerateArray().Select(c => c.GetString()!).ToList();
        Assert.Equal(t.GetProperty("expected").GetString(), CellFormat.RowsToTsv(rows, cols));
    }
}
