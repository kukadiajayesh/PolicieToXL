using ClosedXML.Excel;
using PdfXl.Core.Config;
using PdfXl.Core.Extraction;
using PdfXl.Core.Watch;

namespace PdfXl.Core.Tests;

public class FolderWatcherTests
{
    private sealed class Harness
    {
        public string Folder = TestSupport.TempDir();
        public DateTimeOffset Now = DateTimeOffset.Now;
        public List<(string Path, string Model)> Calls = [];
        public Func<string, string, Dictionary<string, string>> Extract = (p, _) => new()
        {
            ["Document Type"] = "Insurance", ["Party Name"] = "=HYPERLINK(\"x\")", ["Premium"] = "100", ["Source File"] = Path.GetFileName(p),
        };
        public List<(string Title, string Message)> Notes = [];
        public ConfigStore Config;
        public FolderWatcher Watcher;
        public List<string> Models = ["gemini-a", "gemini-b"];

        public Harness()
        {
            Config = new ConfigStore(Path.Combine(TestSupport.TempDir(), "config.json"), new PlainSecretProtector());
            Watcher = new FolderWatcher(
                (p, m, _) => { Calls.Add((p, m)); return Task.FromResult(Extract(p, m)); },
                () => Models, Config, (t, m) => Notes.Add((t, m)), () => Now)
            { SettleTime = TimeSpan.FromSeconds(3) };
            Config.Write("watch_folder", Folder);
            Config.Write("watch_enabled", true);
        }

        public string Excel => Path.Combine(Folder, FolderWatcher.DefaultWorkbookName);

        public string AddPdf(string name)
        {
            var p = Path.Combine(Folder, name);
            File.WriteAllText(p, "%PDF-1.4 fake");
            File.SetLastWriteTimeUtc(p, Now.UtcDateTime.AddSeconds(-10));
            return p;
        }

        /// <summary>First tick sees new files, the next (after the settle time) processes them.</summary>
        public async Task SettleAndTick()
        {
            await Watcher.TickAsync();
            Now += TimeSpan.FromSeconds(4);
            await Watcher.TickAsync();
        }
    }

    [Fact]
    public async Task NewPdf_IsExtractedOnce_AndAppendedAsText()
    {
        var h = new Harness();
        h.AddPdf("a.pdf");
        h.AddPdf("notes.txt");
        await h.Watcher.TickAsync();
        Assert.Empty(h.Calls); // not settled yet
        h.Now += TimeSpan.FromSeconds(4);
        await h.Watcher.TickAsync();
        Assert.Single(h.Calls);

        using (var wb = new XLWorkbook(h.Excel))
        {
            var ws = wb.Worksheet("Insurance");
            Assert.Equal("Party Name", ws.Cell(1, 1).GetString());
            Assert.Equal("=HYPERLINK(\"x\")", ws.Cell(2, 1).GetString());
            Assert.False(ws.Cell(2, 1).HasFormula);
            Assert.Equal("a.pdf", ws.Cell(2, 10).GetString());
        }
        Assert.Contains(h.Notes, n => n.Message == "a.pdf added to Extracted Policies.xlsx");

        h.Now += TimeSpan.FromSeconds(10);
        await h.Watcher.TickAsync();
        Assert.Single(h.Calls); // already in the workbook
        Assert.Equal(1, h.Watcher.Status().ProcessedSession);
    }

    [Fact]
    public async Task LaterPdfs_AreAppendedToTheExistingWorkbook()
    {
        var h = new Harness();
        h.AddPdf("a.pdf");
        await h.SettleAndTick();
        h.AddPdf("b.pdf");
        await h.SettleAndTick();

        var s = h.Watcher.Status();
        Assert.Equal("", s.LastError);
        Assert.Equal(0, s.UnsavedRows);
        using var wb = new XLWorkbook(h.Excel);
        var ws = wb.Worksheet("Insurance");
        Assert.Equal("a.pdf", ws.Cell(2, 10).GetString());
        Assert.Equal("b.pdf", ws.Cell(3, 10).GetString());
    }

    [Fact]
    public async Task FitnessRows_GoToTheirOwnSheet_InSavedColumnOrder()
    {
        var h = new Harness();
        h.Config.Set("watch_column_order", new Dictionary<string, List<string>> { ["Vehicle Fitness"] = ["Expiry Date", "Bogus"] });
        h.Extract = (p, _) => new() { ["Document Type"] = "Vehicle Fitness", ["Vehicle No"] = "GJ01", ["Expiry Date"] = "1/1/30", ["Source File"] = Path.GetFileName(p) };
        h.AddPdf("f.pdf");
        await h.SettleAndTick();
        using var wb = new XLWorkbook(h.Excel);
        var ws = wb.Worksheet("Vehicle Fitness");
        Assert.Equal(["Expiry Date", "Vehicle No", "Date", "Start Date", "Source File"],
            Enumerable.Range(1, 5).Select(c => ws.Cell(1, c).GetString()));
        Assert.Equal("GJ01", ws.Cell(2, 2).GetString());
    }

    [Fact]
    public async Task RetryableErrors_FallBackThroughModels()
    {
        var h = new Harness();
        h.Config.Write("watch_model", "gemini-b");
        h.Extract = (p, m) => m == "gemini-b" ? throw new GeminiException("rate", retryable: true)
            : new() { ["Party Name"] = "ok", ["Source File"] = Path.GetFileName(p) };
        h.AddPdf("a.pdf");
        await h.SettleAndTick();
        Assert.Equal(["gemini-b", "gemini-a"], h.Calls.Select(c => c.Model));
        Assert.Equal("done", h.Watcher.Status().Events[0].Kind);
        Assert.Equal("gemini-a", h.Watcher.Status().Events[0].Model);
    }

    [Fact]
    public async Task AllModelsRateLimited_Pauses_ThenResumes()
    {
        var h = new Harness();
        var limited = true;
        h.Extract = (p, _) => limited ? throw new GeminiException("rate", retryable: true)
            : new() { ["Party Name"] = "ok", ["Source File"] = Path.GetFileName(p) };
        h.AddPdf("a.pdf");
        h.AddPdf("b.pdf");
        await h.SettleAndTick();
        var s = h.Watcher.Status();
        Assert.Equal(60, s.PausedFor);
        Assert.Equal(2, h.Calls.Count); // a.pdf on both models; b.pdf left queued
        Assert.Contains(h.Notes, n => n.Title == "Paused — rate limit");

        limited = false;
        h.Now += TimeSpan.FromSeconds(30);
        await h.Watcher.TickAsync();
        Assert.Equal(2, h.Calls.Count); // still paused
        h.Now += TimeSpan.FromSeconds(31);
        await h.Watcher.TickAsync();
        Assert.Equal(2, h.Watcher.Status().ProcessedSession);
    }

    [Fact]
    public async Task HardFailure_WaitsForRetry()
    {
        var h = new Harness();
        var fail = true;
        h.Extract = (p, _) => fail ? throw new InvalidOperationException("Could not read a.pdf")
            : new() { ["Party Name"] = "ok", ["Source File"] = Path.GetFileName(p) };
        h.AddPdf("a.pdf");
        await h.SettleAndTick();
        Assert.Single(h.Calls); // not retryable: no other models tried
        Assert.Equal("Could not read a.pdf", Assert.Single(h.Watcher.Status().Failed).Error);
        Assert.Contains(h.Notes, n => n.Title == "Finished with errors");

        fail = false;
        h.Now += TimeSpan.FromSeconds(10);
        await h.Watcher.TickAsync();
        Assert.Single(h.Calls); // unchanged file isn't retried on its own
        h.Watcher.RetryFailed();
        await h.Watcher.TickAsync();
        Assert.Equal(2, h.Calls.Count);
        Assert.Empty(h.Watcher.Status().Failed);
    }

    [Fact]
    public async Task DeletingAWorkbookRow_ReprocessesThatPdf()
    {
        var h = new Harness();
        h.AddPdf("a.pdf");
        await h.SettleAndTick();
        using (var wb = new XLWorkbook(h.Excel))
        {
            wb.Worksheet("Insurance").Row(2).Delete();
            wb.Save();
        }
        File.SetLastWriteTimeUtc(h.Excel, DateTime.UtcNow.AddMinutes(1)); // make sure the cache sees a change
        h.Now += TimeSpan.FromSeconds(10);
        await h.Watcher.TickAsync();
        Assert.Equal(2, h.Calls.Count);
    }

    [Fact]
    public async Task NewFolder_ResetsWorkbookToItsDefault()
    {
        var h = new Harness();
        h.Config.Write("watch_excel", "/elsewhere/book.xlsx");
        Assert.Equal("/elsewhere/book.xlsx", h.Watcher.Settings().Excel);
        var other = TestSupport.TempDir();
        h.Watcher.Configure(folder: other);
        Assert.Equal(Path.Combine(other, FolderWatcher.DefaultWorkbookName), h.Watcher.Settings().Excel);
        await h.Watcher.StopAsync();
    }
}
