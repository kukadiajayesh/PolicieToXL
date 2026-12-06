// Command-line extraction without the UI (port of `python extract_policies.py`):
//   pdfxl <folder> [output.xlsx] [--model NAME]
// Needs GEMINI_API_KEY (or GOOGLE_API_KEY). Writes one sheet per document type.
using ClosedXML.Excel;
using PdfXl.Core;
using PdfXl.Core.Config;
using PdfXl.Core.Extraction;

var positional = new List<string>();
var model = GeminiModels.DefaultModel;
for (int i = 0; i < args.Length; i++)
{
    if (args[i] == "--model" && i + 1 < args.Length) model = args[++i];
    else positional.Add(args[i]);
}
var folder = positional.ElementAtOrDefault(0) ?? ".";
var output = positional.ElementAtOrDefault(1) ?? "policies.xlsx";

var pdfs = Directory.Exists(folder)
    ? Directory.EnumerateFiles(folder).Where(p => p.EndsWith(".pdf", StringComparison.OrdinalIgnoreCase)).Order(StringComparer.Ordinal).ToList()
    : [];
if (pdfs.Count == 0)
{
    Console.WriteLine($"No PDFs found in {folder}");
    return 0;
}

// The env var is all this tool reads (the app's saved key is encrypted per Windows account).
var config = new ConfigStore(Path.Combine(Path.GetTempPath(), "pdfxl-cli-config.json"), new PlainSecretProtector());
if (config.GeminiKey().Length == 0)
{
    Console.WriteLine("ERR: GEMINI_API_KEY or GOOGLE_API_KEY environment variable is required.");
    return 1;
}
var service = new ExtractionService(new GeminiClient(), config);

var rows = new List<Dictionary<string, string>>();
foreach (var path in pdfs)
{
    try
    {
        var row = await service.ExtractForWatchAsync(path, model);
        rows.Add(row);
        Console.WriteLine($"OK  {Path.GetFileName(path)}");
    }
    catch (Exception e)
    {
        Console.WriteLine($"ERR {Path.GetFileName(path)}: {e.Message}");
    }
}
if (rows.Count == 0)
{
    Console.WriteLine("No rows extracted; nothing to write.");
    return 1;
}

using (var wb = new XLWorkbook())
{
    foreach (var (sheet, cols) in Fields.Sheets)
    {
        var mine = rows.Where(r => Fields.DocTypeOf(r) == sheet).ToList();
        if (mine.Count == 0) continue;
        var ws = wb.AddWorksheet(sheet);
        for (int c = 0; c < cols.Count; c++) ws.Cell(1, c + 1).Value = cols[c];
        for (int r = 0; r < mine.Count; r++)
            for (int c = 0; c < cols.Count; c++) ws.Cell(r + 2, c + 1).Value = mine[r].GetValueOrDefault(cols[c]) ?? "";
    }
    try { wb.SaveAs(output); }
    catch (Exception e)
    {
        Console.WriteLine($"ERR could not write {output}: {e.Message}");
        return 1;
    }
}
Console.WriteLine($"\nWrote {rows.Count} rows -> {output}");
foreach (var r in rows)
    Console.WriteLine(string.Join(" | ", Fields.ColumnsFor(Fields.DocTypeOf(r)).Select(c => r.GetValueOrDefault(c))));
return 0;
