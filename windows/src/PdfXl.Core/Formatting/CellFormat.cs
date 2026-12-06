using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace PdfXl.Core.Formatting;

/// <summary>
/// How a cell is shown (and copied): ₹ amounts with Indian digit grouping,
/// DD/MM/YY dates, title-cased names, space-free policy numbers. Port of
/// App.jsx displayValue and friends, so the grid matches the old UI exactly.
/// </summary>
public static partial class CellFormat
{
    private static readonly HashSet<string> AmountCols = ["Premium"];
    private static readonly HashSet<string> DateCols = ["Date Start", "End Date"];
    private static readonly HashSet<string> CamelCols = ["Party Name", "Type of Insurance"];

    private static readonly Dictionary<string, int> Months = new()
    {
        ["jan"] = 0, ["feb"] = 1, ["mar"] = 2, ["apr"] = 3, ["may"] = 4, ["jun"] = 5,
        ["jul"] = 6, ["aug"] = 7, ["sep"] = 8, ["oct"] = 9, ["nov"] = 10, ["dec"] = 11,
    };

    [GeneratedRegex(@"[₹,\s]")] private static partial Regex AmountJunk();
    [GeneratedRegex(@"\.0+$")] private static partial Regex TrailingZeroDecimals();
    [GeneratedRegex(@"^\s*[+-]?(\d+\.?\d*(?:[eE][+-]?\d+)?|\.\d+(?:[eE][+-]?\d+)?)")] private static partial Regex LeadingFloat();
    [GeneratedRegex(@"\s+")] private static partial Regex Spaces();
    [GeneratedRegex(@"\b\w", RegexOptions.ECMAScript)] private static partial Regex WordStart();
    [GeneratedRegex(@"^(\d{1,2})/(\d{1,2})/(\d{2})$")] private static partial Regex DmyShort();
    [GeneratedRegex(@"^(\d{1,2})/(\d{1,2})/(\d{4})$")] private static partial Regex DmyLong();
    [GeneratedRegex(@"^(\d{1,2})-([A-Za-z]{3})-(\d{4})$", RegexOptions.IgnoreCase)] private static partial Regex DMonY();
    [GeneratedRegex(@"^(\d{1,2})\s+([A-Za-z]{3}),?\s+(\d{4})$", RegexOptions.IgnoreCase)] private static partial Regex DSpaceMonY();
    [GeneratedRegex(@"^([A-Za-z]{3})\s+(\d{1,2}),?\s+(\d{4})$", RegexOptions.IgnoreCase)] private static partial Regex MonDY();
    [GeneratedRegex(@"^(\d{1,2})\s+([A-Za-z]{3})\s+'(\d{2})$", RegexOptions.IgnoreCase)] private static partial Regex DMonApostropheY();

    public static string Display(string column, string? raw)
    {
        if (raw is null) return "";
        if (AmountCols.Contains(column)) return FormatAmount(raw);
        if (DateCols.Contains(column)) return FormatDate(raw);
        if (CamelCols.Contains(column)) return ToTitleCase(raw);
        if (column == "Policy No.") return FormatPolicyNo(raw);
        return raw;
    }

    public static string FormatAmount(string? val)
    {
        if (string.IsNullOrEmpty(val)) return "";
        var clean = TrailingZeroDecimals().Replace(AmountJunk().Replace(val, ""), "");
        var m = LeadingFloat().Match(clean); // parseFloat: the longest numeric prefix
        if (!m.Success || !double.TryParse(m.Value, NumberStyles.Float, CultureInfo.InvariantCulture, out var num)) return val;
        return "₹" + IndianGrouping((long)Math.Floor(num + 0.5)); // Math.round: halves round up
    }

    /// <summary>en-IN grouping: last three digits, then pairs (12,34,567).</summary>
    public static string IndianGrouping(long n)
    {
        var neg = n < 0;
        var digits = Math.Abs(n).ToString(CultureInfo.InvariantCulture);
        if (digits.Length <= 3) return (neg ? "-" : "") + digits;
        var sb = new StringBuilder();
        var head = digits[..^3];
        for (int i = 0; i < head.Length; i++)
        {
            if (i > 0 && (head.Length - i) % 2 == 0) sb.Append(',');
            sb.Append(head[i]);
        }
        return (neg ? "-" : "") + sb + "," + digits[^3..];
    }

    public static string FormatPolicyNo(string? val) => string.IsNullOrEmpty(val) ? "" : Spaces().Replace(val, "");

    public static string ToTitleCase(string? val)
    {
        if (string.IsNullOrEmpty(val)) return val ?? "";
        return WordStart().Replace(val.ToLowerInvariant(), m => m.Value.ToUpperInvariant());
    }

    public static string FormatDate(string? val)
    {
        if (string.IsNullOrEmpty(val)) return "";
        var s = val.Trim();
        DateTime? d = null;
        Match m;
        if ((m = DmyShort().Match(s)).Success)
        {
            var y = Int(m.Groups[3]);
            d = Make(y < 50 ? 2000 + y : 1900 + y, Int(m.Groups[2]) - 1, Int(m.Groups[1]));
        }
        if (d is null && (m = DmyLong().Match(s)).Success) d = Make(Int(m.Groups[3]), Int(m.Groups[2]) - 1, Int(m.Groups[1]));
        if (d is null && (m = DMonY().Match(s)).Success) d = Make(Int(m.Groups[3]), Month(m.Groups[2]), Int(m.Groups[1]));
        if (d is null && (m = DSpaceMonY().Match(s)).Success) d = Make(Int(m.Groups[3]), Month(m.Groups[2]), Int(m.Groups[1]));
        if (d is null && (m = MonDY().Match(s)).Success) d = Make(Int(m.Groups[3]), Month(m.Groups[1]), Int(m.Groups[2]));
        if (d is null && (m = DMonApostropheY().Match(s)).Success) d = Make(2000 + Int(m.Groups[3]), Month(m.Groups[2]), Int(m.Groups[1]));
        if (d is not { } date) return s;
        return $"{date.Day:00}/{date.Month:00}/{date.Year % 100:00}";
    }

    private static int Int(Group g) => int.Parse(g.Value, CultureInfo.InvariantCulture);
    private static int? Month(Group g) => Months.TryGetValue(g.Value.ToLowerInvariant(), out var v) ? v : null;

    /// <summary>JS new Date(y, m, d): out-of-range months/days roll over; 2-digit years mean 19xx.</summary>
    private static DateTime? Make(int year, int? month0, int day)
    {
        if (month0 is null) return null;
        if (year is >= 0 and <= 99) year += 1900;
        try { return new DateTime(year, 1, 1).AddMonths(month0.Value).AddDays(day - 1); }
        catch (ArgumentOutOfRangeException) { return null; }
    }

    // ── clipboard ───────────────────────────────────────────────────────────

    /// <summary>Tab-separated, which Excel and Google Sheets split into columns on paste.</summary>
    public static string TsvField(string? value)
    {
        var s = value ?? "";
        return s.IndexOfAny(['\t', '"', '\r', '\n']) >= 0 ? "\"" + s.Replace("\"", "\"\"") + "\"" : s;
    }

    public static string RowsToTsv(IEnumerable<IReadOnlyDictionary<string, string>> rows, IReadOnlyList<string> cols) =>
        string.Join("\n", rows.Select(r => string.Join("\t", cols.Select(c => TsvField(Display(c, r.GetValueOrDefault(c))))))) + "\n";
}
