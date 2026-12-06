using PdfXl.Core.Extraction;
using SkiaSharp;

namespace PdfXl.Core.Preview;

/// <summary>A located field to outline on a full-page render.</summary>
public sealed record HighlightBox(string Label, double X0, double Top, double X1, double Bottom);

/// <summary>
/// Highlighted renders of the source PDF for verifying extracted values (port
/// of doc_preview.py). The desktop app reads the user's files in place, so the
/// web build's upload copies and doc_id registry aren't needed: documents are
/// addressed by path.
/// </summary>
public static class DocPreview
{
    public const double Scale = 3.0; // render resolution (points → pixels)
    private const double PadX = 70;  // context kept left/right of the value, in points
    private const double PadY = 26;  // context kept above/below the value, in points
    private const int CacheSize = 8;

    private static readonly SKColor Fill = new(255, 214, 0, 70), Outline = new(240, 150, 0, 255);
    private static readonly SKColor SelFill = new(255, 60, 60, 70), SelOutline = new(220, 20, 20, 255);

    // Most-recently-used first. Rendering a page at 3× is the slow part; the
    // verify modal and hover previews hit the same few pages over and over.
    private static readonly LinkedList<(string Key, SKBitmap Page)> Cache = new();
    private static readonly object CacheGate = new();

    public static int PageCount(string path)
    {
        var bytes = ReadPdf(path);
        return PdfRender.PageCount(bytes);
    }

    private static byte[] ReadPdf(string path)
    {
        if (!File.Exists(path)) throw new FileNotFoundException($"{Path.GetFileName(path)} is no longer at {Path.GetDirectoryName(path)}", path);
        return File.ReadAllBytes(path);
    }

    /// <summary>Full page at <see cref="Scale"/>; cached, so callers must not dispose or modify it.</summary>
    private static SKBitmap RenderPage(string path, int pageNo)
    {
        var info = new FileInfo(path);
        var key = $"{info.FullName}|{(info.Exists ? info.LastWriteTimeUtc.Ticks : 0)}|{pageNo}";
        lock (CacheGate)
        {
            var node = Cache.First;
            while (node is not null && node.Value.Key != key) node = node.Next;
            if (node is not null)
            {
                Cache.Remove(node);
                Cache.AddFirst(node);
                return node.Value.Page;
            }
        }
        var page = PdfRender.RenderPage(ReadPdf(path), pageNo, Scale);
        lock (CacheGate)
        {
            Cache.AddFirst((key, page));
            while (Cache.Count > CacheSize)
            {
                // Evicted bitmaps may still be in use by a concurrent caller; let the GC finalize them.
                Cache.RemoveLast();
            }
        }
        return page;
    }

    /// <summary>Keep an outline fully inside the canvas (a stroke centred on the edge would be half clipped).</summary>
    private static SKRect ClampBox(double x0, double y0, double x1, double y1, int w, int h, double inset = 2)
    {
        static float C(double v, double lo, double hi) => (float)Math.Max(lo, Math.Min(v, hi));
        return new SKRect(C(x0, inset, w - inset), C(y0, inset, h - inset), C(x1, inset, w - inset), C(y1, inset, h - inset));
    }

    private static void DrawBox(SKCanvas canvas, SKRect r, SKColor fill, SKColor outline, float width)
    {
        using var f = new SKPaint { Color = fill, Style = SKPaintStyle.Fill, IsAntialias = false };
        using var o = new SKPaint { Color = outline, Style = SKPaintStyle.Stroke, StrokeWidth = width, IsAntialias = false };
        canvas.DrawRect(r, f);
        // PIL draws the outline inside the rectangle; inset the stroke by half its width to match.
        var half = width / 2f;
        canvas.DrawRect(new SKRect(r.Left + half, r.Top + half, r.Right - half, r.Bottom - half), o);
    }

    private static byte[] Png(SKBitmap bmp)
    {
        using var img = SKImage.FromBitmap(bmp);
        using var data = img.Encode(SKEncodedImageFormat.Png, 100);
        return data.ToArray();
    }

    /// <summary>PNG of a zoomed, highlighted crop around <paramref name="bbox"/> ([x0, top, x1, bottom] in points).</summary>
    public static byte[] RenderCrop(string path, int pageNo, double[] bbox)
    {
        if (bbox.Length != 4 || bbox[2] <= bbox[0] || bbox[3] <= bbox[1] || pageNo < 0)
            throw new ArgumentException("Bad preview parameters.");
        var (x0, top, x1, bottom) = (bbox[0], bbox[1], bbox[2], bbox[3]);
        var page = RenderPage(path, pageNo);
        const double s = Scale;
        int cx0 = Math.Max(0, (int)((x0 - PadX) * s));
        int cy0 = Math.Max(0, (int)((top - PadY) * s));
        int cx1 = Math.Min(page.Width, (int)((x1 + PadX) * s));
        int cy1 = Math.Min(page.Height, (int)((bottom + PadY) * s));
        if (cx1 <= cx0 || cy1 <= cy0) throw new ArgumentException("Box is outside the page");

        // ExtractSubset shares the cached page's pixels: copy before drawing on it.
        using var subset = new SKBitmap();
        if (!page.ExtractSubset(subset, new SKRectI(cx0, cy0, cx1, cy1))) throw new ArgumentException("Box is outside the page");
        using var crop = subset.Copy();
        using (var canvas = new SKCanvas(crop))
        {
            var r = ClampBox(x0 * s - cx0 - 2, top * s - cy0 - 2, x1 * s - cx0 + 2, bottom * s - cy0 + 2, crop.Width, crop.Height);
            DrawBox(canvas, r, Fill, Outline, 2);
        }
        return Png(crop);
    }

    /// <summary>
    /// PNG of a full page with every box on it outlined; the box labelled
    /// <paramref name="selectedLabel"/> is drawn last, in red with a thicker border.
    /// </summary>
    public static byte[] RenderPageWithHighlights(string path, int pageNo, IEnumerable<HighlightBox> boxes, string? selectedLabel = null)
    {
        if (pageNo < 0) throw new ArgumentException("Bad page number.");
        var page = RenderPage(path, pageNo);
        using var outBmp = page.Copy();
        using (var canvas = new SKCanvas(outBmp))
        {
            const double s = Scale;
            foreach (var b in boxes.OrderBy(b => b.Label == selectedLabel))
            {
                var selected = b.Label == selectedLabel;
                var width = selected ? 3 : 2;
                var r = ClampBox(b.X0 * s - width, b.Top * s - width, b.X1 * s + width, b.Bottom * s + width,
                                 page.Width, page.Height, inset: width);
                DrawBox(canvas, r, selected ? SelFill : Fill, selected ? SelOutline : Outline, width);
            }
        }
        return Png(outBmp);
    }
}
