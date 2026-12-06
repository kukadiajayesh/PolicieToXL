using PdfXl.Core.Extraction;

namespace PdfXl.Core;

/// <summary>One document's result: field values plus where to find each value in the source PDF.</summary>
public sealed class ExtractedRow
{
    public Dictionary<string, string> Values { get; set; } = new();

    /// <summary>The source PDF on disk (for previews). May no longer exist when restored from history.</summary>
    public string? SourcePath { get; set; }

    public Dictionary<string, FieldLocation> Locations { get; set; } = new();

    public string DocType => Fields.DocTypeOf(Values);

    public ExtractedRow Clone() => new()
    {
        Values = new Dictionary<string, string>(Values),
        SourcePath = SourcePath,
        Locations = new Dictionary<string, FieldLocation>(Locations),
    };
}
