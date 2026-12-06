using System.Globalization;
using System.Text.RegularExpressions;

namespace PdfXl.Core.Extraction;

/// <summary>Which listed Gemini models to offer and which to recommend.</summary>
public static partial class GeminiModels
{
    public const string DefaultModel = "gemini-2.5-flash";

    // Google still lists retired generations and specialty models that can't do
    // JSON field extraction; keep the list to models that actually work.
    private const double MinVersion = 2.5;
    private static readonly string[] NonText = ["tts", "image", "robotics", "computer-use", "lyria", "omni"];
    // Pass the probe but aren't general text→JSON models: never the default.
    private static readonly string[] NotDefault = ["transcribe", "customtools", "banana", "lite"];

    [GeneratedRegex(@"gemini-(\d+(?:\.\d+)?)")] private static partial Regex AnyVersion();
    [GeneratedRegex(@"^gemini-(\d+(?:\.\d+)?)-")] private static partial Regex LeadingVersion();

    /// <summary>True when a listed model can serve text→JSON extraction.</summary>
    public static bool IsUsable(string name)
    {
        var ln = name.ToLowerInvariant();
        if (NonText.Any(ln.Contains)) return false;
        var m = AnyVersion().Match(ln);
        // Versionless aliases (gemini-flash-latest) are always current.
        return !m.Success || double.Parse(m.Groups[1].Value, CultureInfo.InvariantCulture) >= MinVersion;
    }

    /// <summary>
    /// The newest Gemini version wins regardless of family. At the same version,
    /// stable beats preview/exp, then flash beats pro, then the alphabetically
    /// earlier name.
    /// </summary>
    public static string Recommended(IReadOnlyList<string> names)
    {
        string best = "";
        (double ver, bool stable, bool flash, string ln)? bestKey = null;
        foreach (var n in names)
        {
            var ln = n.ToLowerInvariant();
            if (NotDefault.Any(ln.Contains)) continue;
            var m = LeadingVersion().Match(ln);
            if (!m.Success) continue;
            var key = (double.Parse(m.Groups[1].Value, CultureInfo.InvariantCulture),
                       !(ln.Contains("preview") || ln.Contains("exp")), ln.Contains("flash"), ln);
            if (bestKey is null || Compare(key, bestKey.Value) > 0) { best = n; bestKey = key; }
        }
        if (best.Length > 0) return best;
        if (names.Contains("gemini-flash-latest")) return "gemini-flash-latest";
        foreach (var n in names)
        {
            var ln = n.ToLowerInvariant();
            if (ln.Contains("flash") && !new[] { "lite", "preview", "exp", "8b", "thinking" }.Any(ln.Contains)) return n;
        }
        return names.Count > 0 ? names[0] : "";
    }

    private static int Compare((double ver, bool stable, bool flash, string ln) a, (double ver, bool stable, bool flash, string ln) b)
    {
        int c = a.ver.CompareTo(b.ver);
        if (c != 0) return c;
        if ((c = a.stable.CompareTo(b.stable)) != 0) return c;
        if ((c = a.flash.CompareTo(b.flash)) != 0) return c;
        // Python compared [-ord(ch) for ch in name]: an earlier character wins,
        // and when one name is a prefix of the other the longer one wins.
        for (int i = 0; i < Math.Min(a.ln.Length, b.ln.Length); i++)
            if (a.ln[i] != b.ln[i]) return b.ln[i].CompareTo(a.ln[i]);
        return a.ln.Length.CompareTo(b.ln.Length);
    }

    /// <summary>Flash models first (cheap, plenty for extraction), then by name.</summary>
    public static List<string> SortForDisplay(IEnumerable<string> names) =>
        names.OrderBy(n => n.Contains("flash") ? 0 : 1).ThenBy(n => n, StringComparer.Ordinal).ToList();
}
