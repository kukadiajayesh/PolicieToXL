namespace PdfXl.Core.Extraction;

/// <summary>
/// A Gemini call failed. <see cref="Retryable"/> means another model (or the same
/// one a little later) may well succeed: rate limits, unknown/retired models,
/// overloaded servers and timeouts. Callers fall back through models on it.
/// </summary>
public sealed class GeminiException(string message, bool retryable = false) : Exception(message)
{
    public bool Retryable { get; } = retryable;

    public static bool IsRetryable(Exception e) => e is GeminiException { Retryable: true };
}
