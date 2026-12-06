namespace PdfXl.Core;

/// <summary>Where the app keeps its files. PDFXL_DATA_DIR overrides (tests, portable use).</summary>
public static class AppPaths
{
    public const string AppFolderName = "InsurancePolicyExtractor";

    public static string DataDir
    {
        get
        {
            var dir = Environment.GetEnvironmentVariable("PDFXL_DATA_DIR");
            if (string.IsNullOrWhiteSpace(dir))
                dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), AppFolderName);
            Directory.CreateDirectory(dir);
            return dir;
        }
    }

    public static string ConfigFile => Path.Combine(DataDir, "config.json");
    public static string UsageFile => Path.Combine(DataDir, "usage.json");
    public static string HistoryFile => Path.Combine(DataDir, "history.json");

    /// <summary>The Python build's files, imported once on first run.</summary>
    public static string LegacyConfigFile => Path.Combine(Home, ".pdfxl_config.json");
    public static string LegacyUsageFile => Path.Combine(Home, ".pdfxl_usage.json");

    private static string Home => Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);

    /// <summary>Write text to a temp file and swap it in, so a crash mid-write can't truncate the target.</summary>
    public static void AtomicWrite(string path, string contents)
    {
        var tmp = path + ".tmp";
        File.WriteAllText(tmp, contents);
        File.Move(tmp, path, overwrite: true);
    }
}
