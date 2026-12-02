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
    private static readonly string Root = Path.Combine(AppContext.BaseDirectory, "data");
    private static readonly string History = Path.Combine(Root, "history");

    private static int Main(string[] args)
    {
        if (args.Length > 1 || (args.Length == 1 && args[0] != "--once")) return 2;
        bool once = args.Length == 1;
        try
        {
            Directory.CreateDirectory(Root);
            Directory.CreateDirectory(History);
            RejectReparse(Root);
            RejectReparse(History);
            using var lease = new FileStream(Path.Combine(Root, "collector.lock"), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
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
            try
            {
                computer.Open();
                if (once) { foreach (var hardware in computer.Hardware) Collect(hardware, new List<Reading>(), true); Thread.Sleep(1000); }
                do
                {
                    var cycle = Stopwatch.StartNew();
                    try
                    {
                        var readings = new List<Reading>();
                        bool updateStorage = sequence % 6 == 0 || !storageUpdatedAt.HasValue;
                        foreach (var hardware in computer.Hardware) Collect(hardware, readings, hardware.HardwareType.ToString() != "Storage" || updateStorage);
                        if (updateStorage) storageUpdatedAt = DateTimeOffset.UtcNow;
                        var now = DateTimeOffset.UtcNow;
                        bool cpuThermal = readings.Any(r => r.HardwareType == "Cpu" && r.Name == "CPU Package" && r.Type == "Temperature" && r.Status == "reported");
                        bool cpuPower = readings.Any(r => r.HardwareType == "Cpu" && r.Name == "CPU Package" && r.Type == "Power" && r.Status == "reported");
                        process.Refresh();
                        var quality = cpuThermal && cpuPower ? "cpu_available" : "partial";
                        var snapshot = new
                        {
                            schemaVersion = 1, collectorVersion = "0.1.0", timestamp = now,
                            processId = process.Id, startedAt = process.StartTime.ToUniversalTime(),
                            sequence = ++sequence, intervalSeconds = IntervalSeconds, quality, storageUpdatedAt,
                            sampleDurationMilliseconds = cycle.Elapsed.TotalMilliseconds,
                            workingSetMiB = process.WorkingSet64 / 1048576.0,
                            totalCpuMilliseconds = process.TotalProcessorTime.TotalMilliseconds,
                            sensors = readings
                        };
                        var selected = readings.Where(KeepHistory).Select(r => new { r.Id, r.Value, r.Status }).ToArray();
                        var historyWritten = AppendHistory(now, new { timestamp = now, sequence, processId = process.Id, quality, metrics = selected });
                        AtomicJson("latest.json", snapshot);
                        AtomicJson("status.json", new { timestamp = now, state = "running", quality, sequence, historyWritten });
                        failures = 0;
                    }
                    catch (Exception ex)
                    {
                        failures++;
                        try { AtomicJson("status.json", new { timestamp = DateTimeOffset.UtcNow, state = "error", errorType = ex.GetType().Name, consecutiveFailures = failures }); } catch (Exception) { /* Freshness expires even if status cannot be written. */ }
                        if (once || failures >= 3) return 1;
                    }
                    if (once) return 0;
                    Thread.Sleep(Math.Max(100, IntervalSeconds * 1000 - (int)Math.Min(int.MaxValue, cycle.ElapsedMilliseconds)));
                } while (true);
            }
            finally { computer.Close(); }
        }
        catch (Exception) { return 1; }
    }

    private static void Collect(IHardware hardware, List<Reading> rows, bool update)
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
            rows.Add(new(hardware.Name, category, sensor.Identifier.ToString(), sensor.Name, type, value, status));
        }
        foreach (var sub in hardware.SubHardware) Collect(sub, rows, update);
    }

    private static bool KeepHistory(Reading r) =>
        (r.HardwareType == "Cpu" && (r.Name == "CPU Package" || r.Name == "Core Max" || r.Name == "Core Average" || (r.Type == "Load" && r.Name == "CPU Total"))) ||
        (r.HardwareType.StartsWith("Gpu", StringComparison.Ordinal) && (r.Type == "Temperature" || r.Type == "Power" || r.Name == "GPU Core" || r.Name == "D3D Dedicated Memory Used")) ||
        (r.HardwareType == "Memory" && r.Type == "Load") ||
        (r.HardwareType == "Storage" && (r.Name == "Composite Temperature" || r.Name == "Life" || r.Name == "Percentage Used" || r.Name == "Available Spare")) ||
        (r.HardwareType == "Battery" && r.Type == "Level");

    private static bool AppendHistory(DateTimeOffset now, object sample)
    {
        string day = now.UtcDateTime.ToString("yyyyMMdd", CultureInfo.InvariantCulture);
        var cutoff = now.UtcDateTime.Date.AddDays(-6);
        foreach (var path in Directory.EnumerateFiles(History, "*.jsonl", SearchOption.TopDirectoryOnly))
        {
            string key = Path.GetFileNameWithoutExtension(path);
            if (DateTime.TryParseExact(key, "yyyyMMdd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var date) &&
                date.Date < cutoff)
            {
                RejectReparse(path);
                File.Delete(path);
            }
        }
        // Bound future-dated files too without erasing them after a clock rollback.
        string file = Path.Combine(History, day + ".jsonl");
        if (!File.Exists(file) && Directory.EnumerateFiles(History, "*.jsonl").Count() >= 7) return false;
        if (File.Exists(file)) RejectReparse(file);
        byte[] line = Utf8.GetBytes(JsonSerializer.Serialize(sample, Json) + "\n");
        using var output = new FileStream(file, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.Read);
        bool needsNewline = false;
        if (output.Length > 0) { output.Seek(-1, SeekOrigin.End); needsNewline = output.ReadByte() != 10; }
        if (output.Length + line.Length + (needsNewline ? 1 : 0) > DailyLimit) return false;
        output.Seek(0, SeekOrigin.End);
        if (needsNewline) output.WriteByte(10);
        output.Write(line);
        output.Flush();
        return true;
    }

    private static void AtomicJson(string name, object value)
    {
        string target = Path.Combine(Root, name);
        string temporary = target + ".tmp";
        if (File.Exists(temporary)) RejectReparse(temporary);
        if (File.Exists(target)) RejectReparse(target);
        File.WriteAllText(temporary, JsonSerializer.Serialize(value, Json), Utf8);
        for (int attempt = 0; ; attempt++)
        {
            try { File.Move(temporary, target, true); return; }
            catch (Exception ex) when (attempt < 4 && (ex is IOException || ex is UnauthorizedAccessException)) { Thread.Sleep(50); }
        }
    }

    private static void RejectReparse(string path)
    {
        if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
            throw new IOException("Unexpected reparse point in telemetry path.");
    }
}
