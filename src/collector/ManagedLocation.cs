using System.Text.RegularExpressions;

internal sealed record ManagedLocation(string Data, string Digest)
{
    internal static ManagedLocation Resolve(string executableDirectory, string programFiles)
    {
        string path = Path.TrimEndingDirectorySeparator(Path.GetFullPath(executableDirectory));
        string trustedBase = Path.TrimEndingDirectorySeparator(Path.GetFullPath(programFiles));
        var collector = new DirectoryInfo(path);
        var digest = collector.Parent;
        var payloads = digest?.Parent;
        var root = payloads?.Parent;
        if (collector.Name != "collector" || digest is null || payloads?.Name != "payloads" || root?.Parent is null ||
            !Regex.IsMatch(digest.Name, @"\A[0-9A-F]{64}\z", RegexOptions.CultureInvariant) ||
            (root.Name != "PCDiagnostics-Managed" && !Regex.IsMatch(root.Name, @"\APCDiagnostics-Deployment-Qualification-[0-9a-f]{12}\z", RegexOptions.CultureInvariant)) ||
            !string.Equals(root.Parent.FullName, trustedBase, StringComparison.OrdinalIgnoreCase))
            throw new IOException("Managed collector must reside in a protected managed payload.");
        // No arbitrary data-path arguments or environment overrides.
        // The authorized administrator must establish and verify the ACL boundary.
        return new ManagedLocation(Path.Combine(root.FullName, "data"), digest.Name);
    }
}
