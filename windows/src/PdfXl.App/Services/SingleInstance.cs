namespace PdfXl.App.Services;

/// <summary>
/// One running copy per user. A second launch signals the first to show its
/// window and exits (replaces the old "port already in use → open browser" check).
/// </summary>
public sealed class SingleInstance : IDisposable
{
    private readonly Mutex _mutex;
    private readonly EventWaitHandle _activate;
    private readonly RegisteredWaitHandle? _wait;

    public bool IsFirst { get; }

    public SingleInstance(string name, Action onActivate)
    {
        _mutex = new Mutex(true, $@"Local\{name}.Instance", out var created);
        IsFirst = created;
        _activate = new EventWaitHandle(false, EventResetMode.AutoReset, $@"Local\{name}.Activate");
        if (IsFirst)
            _wait = ThreadPool.RegisterWaitForSingleObject(_activate, (_, _) => onActivate(), null, Timeout.Infinite, executeOnlyOnce: false);
    }

    /// <summary>Ask the running copy to come to the front.</summary>
    public void SignalFirst() => _activate.Set();

    public void Dispose()
    {
        _wait?.Unregister(null);
        _activate.Dispose();
        if (IsFirst)
        {
            try { _mutex.ReleaseMutex(); } catch (ApplicationException) { }
        }
        _mutex.Dispose();
    }
}
