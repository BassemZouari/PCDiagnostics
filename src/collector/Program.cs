using System.Diagnostics;
using System.Globalization;
using System.Text;
using System.Text.Json;
using LibreHardwareMonitor.Hardware;

internal static class Program
{
    private const int IntervalSeconds = 10;
    private const long DailyLimit = 24L * 1024 * 1024;
    private static readonly JsonSerializerOptions Json = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };
    private static readonly UTF8Encoding Utf8 = new(false);
    private sealed record Reading(string Hardware, string HardwareType, string Id, string Name, string Type, float? Value, string Status);
    private static string Root = Path.Combine(AppContext.BaseDirectory, "data");
    private static string? DeploymentDigest;
    private static string History => Path.Combine(Root, "history");

    private static int Main(string[] args)
    {
        if (args.Length > 1 || (args.Length == 1 && args[0] != "--once" && args[0] != "--managed")) return 2;
        try
        {
            TelemetryPaths.DirectoryChain(AppContext.BaseDirectory, false);
            if (args.Length == 1 && args[0] == "--managed")
            {
                var location = ManagedLocation.Resolve(AppContext.BaseDirectory, Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles));
                Root = location.Data;
                DeploymentDigest = location.Digest;
            }
            TelemetryPaths.DirectoryChain(Root, true);
            TelemetryPaths.DirectoryChain(History, true);
            using var lease = TelemetryPaths.OpenWrite(Path.Combine(Root, "collector.lock"), exclusive: true);
            return Run(args.Length == 1 && args[0] == "--once");
        }
        catch (Exception) { return 1; } // Never publish into an unverified tree or without lease ownership.
    }

    private static int Run(bool once)
    {
        using var process = Process.GetCurrentProcess();
        var computer = new Computer
        {
            IsCpuEnabled = true, IsGpuEnabled = true, IsMemoryEnabled = true,
            IsStorageEnabled = true, IsBatteryEnabled = true,
            IsNetworkEnabled = false, IsMotherboardEnabled = false,
            IsControllerEnabled = false, IsPsuEnabled = false, IsPowerMonitorEnabled = false
        };
        long sequence = 0;
        int failures = 0;
        DateTimeOffset? storageUpdatedAt = null;
        string stage = "open";
        try
        {
            computer.Open();
            if (once)
            {
                Sample(computer, true, new List<Reading>(), new CollectionSafety());
                Thread.Sleep(1000);
            }
            do
            {
                var cycle = Stopwatch.StartNew();
                try
                {
                    stage = "collection";
                    var readings = new List<Reading>();
                    var safety = new CollectionSafety();
                    bool updateStorage = sequence % 6 == 0 || !storageUpdatedAt.HasValue;
                    bool storageOk = Sample(computer, updateStorage, readings, safety);
                    if (!storageOk) storageUpdatedAt = null;
                    else if (updateStorage) storageUpdatedAt = DateTimeOffset.UtcNow;
                    if (readings.Count == 0 && safety.FailureCount > 0)
                        throw new IOException("No successful device readings.");
                    var now = DateTimeOffset.UtcNow;
                    bool cpuThermal = readings.Any(r => r.HardwareType == "Cpu" && r.Name == "CPU Package" && r.Type == "Temperature" && r.Status == "reported");
                    bool cpuPower = readings.Any(r => r.HardwareType == "Cpu" && r.Name == "CPU Package" && r.Type == "Power" && r.Status == "reported");
                    process.Refresh();
                    var quality = cpuThermal && cpuPower && safety.FailureCount == 0 ? "cpu_available" : "partial";
                    var snapshot = new
                    {
                        schemaVersion = 1, collectorVersion = "0.2.0-dev.3", deploymentDigest = DeploymentDigest, timestamp = now,
                        processId = process.Id, startedAt = process.StartTime.ToUniversalTime(),
                        sequence = ++sequence, intervalSeconds = IntervalSeconds, quality, storageUpdatedAt,
                        sampleDurationMilliseconds = cycle.Elapsed.TotalMilliseconds,
                        workingSetMiB = process.WorkingSet64 / 1048576.0,
                        totalCpuMilliseconds = process.TotalProcessorTime.TotalMilliseconds,
                        deviceFailureCount = safety.FailureCount, deviceFailures = safety.Failures,
                        sensors = readings
                    };
                    var selected = readings.Where(KeepHistory).Select(r => new { r.Id, r.Value, r.Status }).ToArray();
                    stage = "history";
                    var historyResult = AppendHistory(now, new { timestamp = now, sequence, processId = process.Id, deploymentDigest = DeploymentDigest, quality, metrics = selected });
                    stage = "snapshot";
                    AtomicJson("latest.json", snapshot);
                    stage = "status";
                    AtomicJson("status.json", new { timestamp = now, state = "running", quality, sequence, processId = process.Id, deploymentDigest = DeploymentDigest,
                        deviceFailureCount = safety.FailureCount, historyWritten = historyResult.Written,
                        historyTailDiscardedBytes = historyResult.DiscardedTailBytes });
                    failures = 0;
                }
                catch (Exception ex) when (ex is not OutOfMemoryException)
                {
                    failures++;
                    ReportFailure(process, sequence, stage, ex, failures);
                    if (once || failures >= 3) return 1;
                }
                if (once) return 0;
                Thread.Sleep(Math.Max(100, IntervalSeconds * 1000 - (int)Math.Min(int.MaxValue, cycle.ElapsedMilliseconds)));
            } while (true);
        }
        catch (Exception ex) when (ex is not OutOfMemoryException)
        {
            ReportFailure(process, sequence, stage, ex, failures + 1);
            return 1;
        }
        finally
        {
            try { computer.Close(); }
            catch (Exception ex)
            {
                ReportFailure(process, sequence, "close", ex, failures + 1);
                // A failed close must not be reported as a successful process exit.
                throw;
            }
        }
    }

    private static void ReportFailure(Process process, long sequence, string stage, Exception error, int consecutiveFailures)
    {
        var record = new { timestamp = DateTimeOffset.UtcNow, state = "error", processId = process.Id, sequence, deploymentDigest = DeploymentDigest,
            stage, errorType = error.GetType().Name, consecutiveFailures };
        var result = FailurePublication.Publish(
            () => AtomicJson("failure.json", record),
            () => AtomicJson("status.json", record));
        // No stack trace or arbitrary exception message. A GUI-subsystem host may not capture stderr.
        try { Console.Error.WriteLine($"Collector {stage}: {error.GetType().Name}; marker={result.MarkerWritten}; status={result.StatusWritten}"); }
        catch { }
    }

    private static bool Sample(Computer computer, bool updateStorage, List<Reading> rows, CollectionSafety safety)
    {
        bool storageSeen = false, storageOk = true;
        foreach (var hardware in computer.Hardware)
        {
            string category;
            try { category = hardware.HardwareType.ToString(); }
            catch (Exception ex) when (ex is not OutOfMemoryException)
            { safety.Record("unknown", ex); storageOk = false; continue; }
            bool storage = category == "Storage";
            storageSeen |= storage;
            bool ok = safety.Collect(hardware, rows,
                h => h.HardwareType.ToString(), h => Read(h, !storage || updateStorage), h => h.SubHardware);
            if (storage && !ok) storageOk = false;
        }
        return storageSeen && storageOk;
    }

    private static IEnumerable<Reading> Read(IHardware hardware, bool update)
    {
        if (update) hardware.Update();
        foreach (var sensor in hardware.Sensors)
        {
            float? value = sensor.Value;
            string type = sensor.SensorType.ToString(), category = hardware.HardwareType.ToString();
            string status;
            if (!value.HasValue || !float.IsFinite(value.Value)) { value = null; status = "unavailable"; }
            else if (category == "Cpu" && type == "Power" && value == 0) status = "suspect_zero";
            else status = "reported";
            yield return new(hardware.Name, category, sensor.Identifier.ToString(), sensor.Name, type, value, status);
        }
    }

    private static bool KeepHistory(Reading r) =>
        (r.HardwareType == "Cpu" && (r.Name == "CPU Package" || r.Name == "Core Max" || r.Name == "Core Average" || (r.Type == "Load" && r.Name == "CPU Total"))) ||
        (r.HardwareType.StartsWith("Gpu", StringComparison.Ordinal) && (r.Type == "Temperature" || r.Type == "Power" || r.Name == "GPU Core" || r.Name == "D3D Dedicated Memory Used")) ||
        (r.HardwareType == "Memory" && r.Type == "Load") ||
        (r.HardwareType == "Storage" && (r.Name == "Composite Temperature" || r.Name == "Life" || r.Name == "Percentage Used" || r.Name == "Available Spare")) ||
        (r.HardwareType == "Battery" && r.Type == "Level");

    private static HistoryAppendResult AppendHistory(DateTimeOffset now, object sample)
    {
        TelemetryPaths.DirectoryChain(History, false);
        string day = now.UtcDateTime.ToString("yyyyMMdd", CultureInfo.InvariantCulture);
        var cutoff = now.UtcDateTime.Date.AddDays(-6);
        foreach (var path in Directory.EnumerateFiles(History, "*.jsonl", SearchOption.TopDirectoryOnly))
        {
            string key = Path.GetFileNameWithoutExtension(path);
            if (DateTime.TryParseExact(key, "yyyyMMdd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var date) &&
                date.Date < cutoff)
            {
                TelemetryPaths.CheckExistingFile(path);
                File.Delete(path);
            }
        }
        string file = Path.Combine(History, day + ".jsonl");
        TelemetryPaths.CheckExistingFile(file);
        if (!File.Exists(file) && Directory.EnumerateFiles(History, "*.jsonl").Count() >= 7) return new(false, 0);
        byte[] line = Utf8.GetBytes(JsonSerializer.Serialize(sample, Json) + "\n");
        using var output = TelemetryPaths.OpenWrite(file, exclusive: false);
        return HistoryJournal.Append(output, line, DailyLimit);
    }

    private static void AtomicJson(string name, object value) =>
        TelemetryPaths.AtomicWrite(Path.Combine(Root, name), Utf8.GetBytes(JsonSerializer.Serialize(value, Json)));
}
