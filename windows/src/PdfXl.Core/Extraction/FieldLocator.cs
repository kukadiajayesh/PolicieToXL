using System.Text;

namespace PdfXl.Core.Extraction;

/// <summary>
/// Finds where each extracted value sits on the page (port of locate_fields /
/// _locate_in_pages). Values and words are normalised to lowercase
/// alphanumerics and matched against each page's concatenated word stream; the
/// union of the matching words' boxes is the field's location.
/// </summary>
public static class FieldLocator
{
    public static string NormToken(string s)
    {
        var sb = new StringBuilder(s.Length);
        foreach (var ch in s.ToLowerInvariant())
            if (ch is >= 'a' and <= 'z' or >= '0' and <= '9') sb.Append(ch);
        return sb.ToString();
    }

    /// <summary>Fields that can't be found (or are shorter than <paramref name="minLen"/> once normalised) are omitted.</summary>
    public static Dictionary<string, FieldLocation> Locate(
        IReadOnlyDictionary<string, string> fields, IReadOnlyList<IReadOnlyList<PdfWord>> pagesWords, int minLen = 3)
    {
        var targets = new Dictionary<string, string>();
        foreach (var (key, val) in fields)
        {
            if (key == Fields.SourceFile || string.IsNullOrEmpty(val)) continue;
            var norm = NormToken(val);
            if (norm.Length >= minLen) targets[key] = norm;
        }
        var found = new Dictionary<string, FieldLocation>();
        if (targets.Count == 0) return found;

        for (int pageNo = 0; pageNo < pagesWords.Count; pageNo++)
        {
            var words = pagesWords[pageNo];
            if (words.Count == 0) continue;
            var concat = new StringBuilder();
            var spans = new List<(int Start, int End, int Word)>();
            for (int wi = 0; wi < words.Count; wi++)
            {
                var nw = NormToken(words[wi].Text);
                if (nw.Length == 0) continue;
                var start = concat.Length;
                concat.Append(nw);
                spans.Add((start, concat.Length, wi));
            }
            var text = concat.ToString();
            foreach (var (key, norm) in targets)
            {
                if (found.ContainsKey(key)) continue;
                var pos = text.IndexOf(norm, StringComparison.Ordinal);
                if (pos < 0) continue;
                var end = pos + norm.Length;
                var hits = spans.Where(s => s.Start < end && s.End > pos).Select(s => words[s.Word]).ToList();
                if (hits.Count == 0) continue;
                found[key] = new FieldLocation(pageNo,
                    [hits.Min(w => w.X0), hits.Min(w => w.Top), hits.Max(w => w.X1), hits.Max(w => w.Bottom)]);
            }
            if (found.Count == targets.Count) break;
        }
        return found;
    }
}
