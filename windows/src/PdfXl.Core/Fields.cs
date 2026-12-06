namespace PdfXl.Core;

/// <summary>Column definitions shared by extraction, the results grid and the workbook.</summary>
public static class Fields
{
    public const string DocumentType = "Document Type";
    public const string SourceFile = "Source File";
    public const string Insurance = "Insurance";
    public const string VehicleFitness = "Vehicle Fitness";

    /// <summary>Canonical order of an extracted row (excluding Source File). extract_policies._LLM_FIELDS.</summary>
    public static readonly IReadOnlyList<string> LlmFields =
    [
        "Document Type", "Party Name", "Insurance Company", "Policy No.", "Reg Number", "Vehicle No",
        "Type of Insurance", "Premium", "Date Start", "End Date", "Date", "Start Date", "Expiry Date",
        "NCB (applied this yr)",
    ];

    public static readonly IReadOnlyList<string> InsuranceColumns =
    [
        "Party Name", "Insurance Company", "Policy No.", "Reg Number", "Type of Insurance", "Premium",
        "Date Start", "End Date", "NCB (applied this yr)", "Source File",
    ];

    public static readonly IReadOnlyList<string> FitnessColumns = ["Vehicle No", "Date", "Start Date", "Expiry Date", "Source File"];

    /// <summary>Workbook sheet → its columns (folder_watch.SHEETS), in tab order.</summary>
    public static readonly IReadOnlyList<KeyValuePair<string, IReadOnlyList<string>>> Sheets =
    [
        new(Insurance, InsuranceColumns),
        new(VehicleFitness, FitnessColumns),
    ];

    public static IReadOnlyList<string> ColumnsFor(string docType) =>
        docType == VehicleFitness ? FitnessColumns : InsuranceColumns;

    /// <summary>Anything that isn't explicitly Vehicle Fitness is treated as Insurance (App.jsx rowDocType).</summary>
    public static string DocTypeOf(IReadOnlyDictionary<string, string> row) =>
        row.TryGetValue(DocumentType, out var t) && t == VehicleFitness ? VehicleFitness : Insurance;

    /// <summary>A saved column order, with unknown names dropped and missing columns appended (App.jsx fullColumnOrder).</summary>
    public static List<string> ApplyOrder(IReadOnlyList<string> baseColumns, IEnumerable<string>? saved)
    {
        var ordered = (saved ?? []).Where(baseColumns.Contains).Distinct().ToList();
        ordered.AddRange(baseColumns.Where(c => !ordered.Contains(c)));
        return ordered;
    }
}
