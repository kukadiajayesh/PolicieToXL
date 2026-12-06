using PDFtoImage;
using SkiaSharp;

namespace PdfXl.Core.Extraction;

/// <summary>
/// Page rendering through PDFium. PDFium is not thread-safe, so every call in
/// the process goes through one lock for the whole open→render→close sequence
/// (extract_policies.PDFIUM_LOCK).
/// </summary>
#pragma warning disable CA1416 // PDFtoImage is supported on Windows, macOS and Linux — all we build for.
public static class PdfRender
{
    public static readonly object Lock = new();

    /// <summary>Points → pixels factor <paramref name="scale"/> (1.0 = 72 dpi), annotations and forms drawn.</summary>
    public static SKBitmap RenderPage(byte[] pdf, int pageIndex, double scale)
    {
        lock (Lock)
        {
            var count = Conversion.GetPageCount(pdf);
            if (pageIndex < 0 || pageIndex >= count)
                throw new ArgumentOutOfRangeException(nameof(pageIndex), $"Page {pageIndex + 1} does not exist");
            var options = new RenderOptions(Dpi: (int)Math.Round(72 * scale), WithAnnotations: true, WithFormFill: true);
            return Conversion.ToImage(pdf, page: pageIndex, options: options);
        }
    }

    public static int PageCount(byte[] pdf)
    {
        lock (Lock) return Conversion.GetPageCount(pdf);
    }

    /// <summary>
    /// The first <paramref name="maxPages"/> pages as base64 JPEGs (2× ≈ 144 dpi,
    /// quality 90 — far smaller than PNG and still crisp for text). A page that
    /// fails to render is skipped rather than sinking the whole request.
    /// </summary>
    public static List<string> PagesToJpegBase64(string path, int maxPages)
    {
        byte[] pdf;
        try { pdf = File.ReadAllBytes(path); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            throw new InvalidOperationException($"Could not open {Path.GetFileName(path)} for rendering: {e.Message}", e);
        }
        int n;
        try { n = Math.Min(PageCount(pdf), maxPages); }
        catch (Exception e)
        {
            throw new InvalidOperationException($"Could not open {Path.GetFileName(path)} for rendering: {e.Message}", e);
        }
        var images = new List<string>();
        for (int i = 0; i < n; i++)
        {
            try
            {
                using var bmp = RenderPage(pdf, i, 2.0);
                using var data = bmp.Encode(SKEncodedImageFormat.Jpeg, 90);
                images.Add(Convert.ToBase64String(data.ToArray()));
            }
            catch (Exception e)
            {
                Logging.Log.Warn("extract", $"Skipping unrenderable page {i + 1} of {Path.GetFileName(path)}: {e.Message}");
            }
        }
        return images;
    }
}
#pragma warning restore CA1416
