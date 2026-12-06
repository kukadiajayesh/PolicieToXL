namespace PdfXl.Core.Extraction;

/// <summary>One word on a page, in PDF points with a top-left origin (pdfplumber's convention).</summary>
public sealed record PdfWord(string Text, double X0, double Top, double X1, double Bottom);

/// <summary>Where a field value sits: 0-based page and [x0, top, x1, bottom] in PDF points, top-left origin.</summary>
public sealed record FieldLocation(int Page, double[] Bbox);
