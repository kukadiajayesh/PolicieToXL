using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;
using PdfXl.Core.Logging;

namespace PdfXl.Core.Extraction;

/// <summary>LLM JSON → canonical row. Port of _parse_llm_json / _normalize_llm_fields.</summary>
public static partial class FieldNormalizer
{
    [GeneratedRegex(@"^```[A-Za-z0-9]*\s*")] private static partial Regex FenceOpen();
    [GeneratedRegex(@"\s*```$")] private static partial Regex FenceClose();
    [GeneratedRegex(@"\{.*\}", RegexOptions.Singleline)] private static partial Regex FirstObject();
    [GeneratedRegex(@"\s+")] private static partial Regex Whitespace();

    /// <summary>
    /// Best-effort parse of a model's answer into an object. Strips markdown fences,
    /// falls back to the first {...} block, and returns an empty map (never throws)
    /// when nothing parseable is there or the payload isn't an object.
    /// </summary>
    public static Dictionary<string, JsonElement> ParseLlmJson(string? raw)
    {
        var empty = new Dictionary<string, JsonElement>();
        if (string.IsNullOrWhiteSpace(raw)) return empty;
        var text = raw.Trim();
        if (text.StartsWith("```", StringComparison.Ordinal))
        {
            text = FenceOpen().Replace(text, "", 1);
            text = FenceClose().Replace(text, "").Trim();
        }
        if (TryParseObject(text, out var obj)) return obj;
        if (TryParse(text, out _)) return empty; // valid JSON, just not an object
        var m = FirstObject().Match(text);
        if (!m.Success)
        {
            Log.Warn("extract", "Could not locate JSON in LLM response");
            return empty;
        }
        if (TryParseObject(m.Value, out obj)) return obj;
        if (!TryParse(m.Value, out _)) Log.Warn("extract", "LLM response was not valid JSON");
        return empty;
    }

    private static bool TryParse(string text, out JsonElement element)
    {
        try
        {
            using var doc = JsonDocument.Parse(text);
            element = doc.RootElement.Clone();
            return true;
        }
        catch (JsonException)
        {
            element = default;
            return false;
        }
    }

    private static bool TryParseObject(string text, out Dictionary<string, JsonElement> obj)
    {
        obj = new Dictionary<string, JsonElement>();
        if (!TryParse(text, out var el) || el.ValueKind != JsonValueKind.Object) return false;
        foreach (var p in el.EnumerateObject()) obj[p.Name] = p.Value; // last duplicate wins, like json.loads
        return true;
    }

    /// <summary>Every canonical key present, values as trimmed strings; Source File left blank for the caller.</summary>
    public static Dictionary<string, string> Normalize(IReadOnlyDictionary<string, JsonElement> fields)
    {
        var row = new Dictionary<string, string>();
        foreach (var key in Fields.LlmFields)
            row[key] = fields.TryGetValue(key, out var v) ? ToText(v).Trim() : "";
        row[Fields.SourceFile] = "";
        return row;
    }

    /// <summary>str(value) as Python would print the decoded JSON value.</summary>
    private static string ToText(JsonElement v) => v.ValueKind switch
    {
        JsonValueKind.Null or JsonValueKind.Undefined => "",
        JsonValueKind.String => v.GetString() ?? "",
        JsonValueKind.True => "True",
        JsonValueKind.False => "False",
        JsonValueKind.Number => v.TryGetInt64(out var i) ? i.ToString(CultureInfo.InvariantCulture) : v.GetDouble().ToString("R", CultureInfo.InvariantCulture),
        _ => v.GetRawText(),
    };

    /// <summary>Drop stray whitespace the OCR/LLM sometimes inserts between digits (app._extract_row).</summary>
    public static void CleanPolicyNo(IDictionary<string, string> row)
    {
        if (row.TryGetValue("Policy No.", out var p) && !string.IsNullOrEmpty(p))
            row["Policy No."] = Whitespace().Replace(p, "");
    }
}
