internal sealed record DeviceFailure(string Category, string ErrorType);

internal sealed class CollectionSafety
{
    private const int FailureLimit = 32;
    internal int FailureCount { get; private set; }
    internal List<DeviceFailure> Failures { get; } = new();

    // Commit a device's readings only when its whole local read succeeds.
    // A failed child does not invalidate its parent's own readings or siblings.
    internal bool Collect<TDevice, TReading>(
        TDevice device, List<TReading> destination,
        Func<TDevice, string> category, Func<TDevice, IEnumerable<TReading>> read,
        Func<TDevice, IEnumerable<TDevice>> children)
    {
        string kind = "unknown";
        TDevice[] descendants;
        try
        {
            kind = category(device);
            var own = read(device).ToArray();
            descendants = children(device).ToArray();
            destination.AddRange(own);
        }
        catch (Exception ex) when (ex is not OutOfMemoryException)
        {
            Record(kind, ex);
            return false;
        }
        bool success = true;
        foreach (var child in descendants)
            if (!Collect(child, destination, category, read, children)) success = false;
        return success;
    }

    internal void Record(string kind, Exception error)
    {
        if (FailureCount < int.MaxValue) FailureCount++;
        if (Failures.Count < FailureLimit)
            Failures.Add(new DeviceFailure(kind, error.GetType().Name));
    }
}

internal static class FailurePublication
{
    // Do not suppress the second write when the first fails.
    internal static (bool MarkerWritten, bool StatusWritten) Publish(Action marker, Action status)
    {
        bool m = false, s = false;
        try { marker(); m = true; } catch (Exception) { }
        try { status(); s = true; } catch (Exception) { }
        return (m, s);
    }
}
