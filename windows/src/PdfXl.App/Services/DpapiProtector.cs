using System.Security.Cryptography;
using System.Text;
using PdfXl.Core.Config;

namespace PdfXl.App.Services;

/// <summary>Encrypts the API key with DPAPI for the current Windows user, so the config file alone is useless elsewhere.</summary>
public sealed class DpapiProtector : ISecretProtector
{
    private static readonly byte[] Entropy = Encoding.UTF8.GetBytes("InsurancePolicyExtractor/gemini-key");

    public string Protect(string plain) =>
        "dpapi:" + Convert.ToBase64String(ProtectedData.Protect(Encoding.UTF8.GetBytes(plain), Entropy, DataProtectionScope.CurrentUser));

    public string Unprotect(string protectedValue)
    {
        if (!protectedValue.StartsWith("dpapi:", StringComparison.Ordinal)) return protectedValue;
        var bytes = Convert.FromBase64String(protectedValue["dpapi:".Length..]);
        return Encoding.UTF8.GetString(ProtectedData.Unprotect(bytes, Entropy, DataProtectionScope.CurrentUser));
    }
}
