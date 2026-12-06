using System.Diagnostics;

namespace PdfXl.App.Services;

/// <summary>Open files, folders and links with their default Windows handler.</summary>
public static class Shell
{
    public static void Open(string target) =>
        Process.Start(new ProcessStartInfo(target) { UseShellExecute = true })?.Dispose();
}
