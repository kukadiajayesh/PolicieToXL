namespace PdfXl.Core.Logging;

/// <summary>
/// In-process log: a bounded buffer of the last 200 lines plus an event the
/// UI's log panel subscribes to. Port of app.py's _UILogHandler (deque(200) +
/// SSE fan-out) — with one in-process UI there is nothing to fan out to.
/// </summary>
public static class Log
{
    public const int Capacity = 200;
    private static readonly LinkedList<string> Buffer = new();
    private static readonly object Gate = new();

    /// <summary>Raised (on the logging thread) for every new line.</summary>
    public static event Action<string>? LineAdded;

    public static IReadOnlyList<string> Snapshot()
    {
        lock (Gate) return Buffer.ToList();
    }

    public static void Info(string source, string message) => Write("INFO", source, message);
    public static void Warn(string source, string message) => Write("WARNING", source, message);
    public static void Error(string source, string message) => Write("ERROR", source, message);

    private static void Write(string level, string source, string message)
    {
        var line = $"{source}: {message}";
        lock (Gate)
        {
            Buffer.AddLast(line);
            while (Buffer.Count > Capacity) Buffer.RemoveFirst();
        }
        System.Diagnostics.Debug.WriteLine($"{DateTime.Now:yyyy-MM-dd HH:mm:ss} [{level}] {line}");
        try { LineAdded?.Invoke(line); }
        catch { /* a broken subscriber must never break extraction */ }
    }
}
