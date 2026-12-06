using System.Text.RegularExpressions;
using UglyToad.PdfPig;
using UglyToad.PdfPig.DocumentLayoutAnalysis.TextExtractor;
using UglyToad.PdfPig.Exceptions;

namespace PdfXl.Core.Extraction;

/// <summary>Text layer + word boxes from a PDF (port of read_document / _is_text_poor).</summary>
public static partial class DocumentReader
{
    /// <summary>Below this many characters the text layer is "poor" and the PDF itself goes to Gemini.</summary>
    public const int MinTextChars = 200;

    [GeneratedRegex(@"[ \t]+")] private static partial Regex Blanks();

    public static bool IsTextPoor(string? text) => (text ?? "").Trim().Length < MinTextChars;

    /// <summary>
    /// Parse a PDF once, returning its text (blanks collapsed) and, when
    /// <paramref name="wantWords"/>, per-page word boxes for the hover preview.
    /// </summary>
    public static (string Text, List<List<PdfWord>> PagesWords) Read(string path, bool wantWords = true)
    {
        var chunks = new List<string>();
        var pagesWords = new List<List<PdfWord>>();
        try
        {
            using var doc = PdfDocument.Open(path);
            foreach (var page in doc.GetPages())
            {
                chunks.Add(ContentOrderTextExtractor.GetText(page) ?? "");
                if (!wantWords) continue;
                var h = page.Height;
                pagesWords.Add(ReadingOrder(page.GetWords()
                    .Where(w => !string.IsNullOrWhiteSpace(w.Text))
                    .Select(w => new PdfWord(w.Text, w.BoundingBox.Left, h - w.BoundingBox.Top, w.BoundingBox.Right, h - w.BoundingBox.Bottom))));
            }
        }
        catch (Exception e)
        {
            var hint = e is PdfDocumentEncryptedException || e.Message.Contains("password", StringComparison.OrdinalIgnoreCase)
                       || e.Message.Contains("decrypt", StringComparison.OrdinalIgnoreCase)
                ? " — the PDF appears to be password-protected" : "";
            throw new InvalidOperationException($"Could not read {Path.GetFileName(path)}: {e.Message}{hint}", e);
        }
        return (Blanks().Replace(string.Join("\n", chunks), " "), pagesWords);
    }

    /// <summary>Line tolerance in points, as pdfplumber's extract_words (y_tolerance=3).</summary>
    private const double LineTolerance = 3;

    /// <summary>
    /// Words in pdfplumber's order: grouped into lines by their top edge (chained
    /// within <see cref="LineTolerance"/>), lines top to bottom, words left to right.
    /// PdfPig returns content-stream order, which for tables interleaves columns —
    /// and field matching runs over the concatenated word stream, so order matters.
    /// </summary>
    internal static List<PdfWord> ReadingOrder(IEnumerable<PdfWord> words)
    {
        var sorted = words.OrderBy(w => w.Top).ToList();
        var result = new List<PdfWord>(sorted.Count);
        var line = new List<PdfWord>();
        double? last = null;
        foreach (var w in sorted)
        {
            if (last is { } l && w.Top - l > LineTolerance)
            {
                result.AddRange(line.OrderBy(x => x.X0));
                line.Clear();
            }
            line.Add(w);
            last = w.Top;
        }
        result.AddRange(line.OrderBy(x => x.X0));
        return result;
    }
}
