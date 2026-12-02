using System.Runtime.InteropServices;
using System.Text;

internal static class SafetyTests
{
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CreateHardLinkW(string newName, string existingName, IntPtr reserved);

    private sealed record Device(string Category, int Value, bool Fails = false, Device[]? Children = null);
    private static IEnumerable<int> Read(Device d)
    {
        yield return d.Value;
        if (d.Fails) throw new IOException("Synthetic device read failure.");
    }

    internal static void Run(Action<string, Action> test, Action<bool> require)
    {
        void Throws(Action action)
        {
            try { action(); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.ComponentModel.Win32Exception) { return; }
            throw new Exception("Expected rejected file operation.");
        }
        test("device_failure_does_not_commit_partial_read", () =>
        {
            var safety = new CollectionSafety();
            var rows = new List<int>();
            var gpu = new Device("Gpu", 1, Children: new[] { new Device("Gpu", 2, true), new Device("Gpu", 3) });
            bool ok = safety.Collect(gpu, rows, d => d.Category, Read, d => d.Children ?? Array.Empty<Device>());
            require(!ok && rows.SequenceEqual(new[] { 1, 3 }) && safety.FailureCount == 1 &&
                safety.Failures.Single() == new DeviceFailure("Gpu", "IOException"));
            require(safety.Collect(new Device("Cpu", 4), rows, d => d.Category, Read, d => d.Children ?? Array.Empty<Device>()));
            require(rows.SequenceEqual(new[] { 1, 3, 4 }));
        });
        test("device_failure_evidence_bounded", () =>
        {
            var safety = new CollectionSafety();
            for (int i = 0; i < 50; i++) safety.Record("Storage", new IOException());
            require(safety.FailureCount == 50 && safety.Failures.Count == 32);
        });
        test("child_enumeration_failure_isolated", () =>
        {
            var safety = new CollectionSafety();
            var rows = new List<int>();
            require(!safety.Collect(new Device("Cpu", 1), rows, d => d.Category, Read,
                _ => throw new IOException("Enumeration failed")));
            require(rows.Count == 0 && safety.FailureCount == 1);
        });
        test("failure_marker_and_status_independent", () =>
        {
            bool marker = false, status = false;
            var a = FailurePublication.Publish(() => throw new IOException(), () => status = true);
            require(!a.MarkerWritten && a.StatusWritten && status);
            var b = FailurePublication.Publish(() => marker = true, () => throw new IOException());
            require(b.MarkerWritten && !b.StatusWritten && marker);
            var c = FailurePublication.Publish(() => throw new IOException(), () => throw new IOException());
            require(!c.MarkerWritten && !c.StatusWritten);
        });
        string root = Path.Combine(Path.GetTempPath(), "pcdiag-safety-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        try
        {
            test("checked_directory_creation", () =>
            {
                string dir = Path.Combine(root, "safe", "child");
                TelemetryPaths.DirectoryChain(dir, true);
                require(Directory.Exists(dir));
            });
            test("checked_lease_excludes_second_writer", () =>
            {
                string file = Path.Combine(root, "lease");
                using var first = TelemetryPaths.OpenWrite(file, exclusive: true);
                Throws(() => { using var other = TelemetryPaths.OpenWrite(file, exclusive: true); });
            });
            test("checked_file_roundtrip", () =>
            {
                string file = Path.Combine(root, "data");
                using (var stream = TelemetryPaths.OpenWrite(file, exclusive: false))
                {
                    stream.Write(Encoding.UTF8.GetBytes("safe"));
                    stream.Flush(true);
                }
                require(File.ReadAllText(file) == "safe");
            });
            test("hardlink_write_rejected_without_target_mutation", () =>
            {
                string target = Path.Combine(root, "target");
                string link = Path.Combine(root, "link");
                File.WriteAllText(target, "untouched");
                if (!CreateHardLinkW(link, target, IntPtr.Zero))
                    throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
                try
                {
                    Throws(() => { using var stream = TelemetryPaths.OpenWrite(link, true); });
                    Throws(() => TelemetryPaths.AtomicWrite(link, Encoding.UTF8.GetBytes("bad")));
                    require(File.ReadAllText(target) == "untouched");
                }
                finally { File.Delete(link); }
            });
            test("atomic_replacement_roundtrip", () =>
            {
                string file = Path.Combine(root, "snapshot");
                TelemetryPaths.AtomicWrite(file, Encoding.UTF8.GetBytes("first"));
                File.WriteAllText(file + ".tmp", "interrupted write");
                TelemetryPaths.AtomicWrite(file, Encoding.UTF8.GetBytes("second"));
                require(File.ReadAllText(file) == "second");
                require(!Directory.EnumerateFiles(root, "*.tmp").Any());
            });
            test("directory_as_file_rejected", () =>
            {
                string dir = Path.Combine(root, "directory");
                Directory.CreateDirectory(dir);
                Throws(() => { using var stream = TelemetryPaths.OpenWrite(dir, true); });
            });
            test("create_new_does_not_replace_existing_file", () =>
            {
                string file = Path.Combine(root, "existing");
                File.WriteAllText(file, "original");
                Throws(() => { using var stream = TelemetryPaths.OpenWrite(file, true, createNew: true); });
                require(File.ReadAllText(file) == "original");
            });
        }
        finally { Directory.Delete(root, recursive: true); }
    }
}
