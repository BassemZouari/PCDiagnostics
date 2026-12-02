using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

internal static class TelemetryPaths
{
    // Path checks complement, never replace, a protected installer-controlled tree.
    internal static void DirectoryChain(string path, bool create)
    {
        string full = Path.GetFullPath(path);
        string root = Path.GetPathRoot(full) ?? throw new IOException("Missing path root.");
        string current = root;
        CheckDirectory(current);
        foreach (string part in full[root.Length..].Split(Path.DirectorySeparatorChar, StringSplitOptions.RemoveEmptyEntries))
        {
            current = Path.Combine(current, part);
            try { CheckDirectory(current); }
            catch (FileNotFoundException) when (create) { Directory.CreateDirectory(current); CheckDirectory(current); }
            catch (DirectoryNotFoundException) when (create) { Directory.CreateDirectory(current); CheckDirectory(current); }
        }
    }

    private static void CheckDirectory(string path)
    {
        var attrs = File.GetAttributes(path);
        if ((attrs & FileAttributes.ReparsePoint) != 0 || (attrs & FileAttributes.Directory) == 0)
            throw new IOException("Unsafe telemetry directory.");
    }

    // OPEN_REPARSE_POINT prevents following a leaf symlink. Verify actual opened file,
    // including hardlink count, before any write or truncation. No CREATE_ALWAYS.
    [StructLayout(LayoutKind.Sequential)]
    private struct FileInfo
    {
        public uint Attributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME Creation, Access, Write;
        public uint Volume, SizeHigh, SizeLow, Links, IndexHigh, IndexLow;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(string path, uint access, uint share, IntPtr security,
        uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetFileInformationByHandle(SafeFileHandle handle, out FileInfo info);

    private static SafeFileHandle OpenChecked(string path, uint access, uint share, uint disposition)
    {
        DirectoryChain(Path.GetDirectoryName(Path.GetFullPath(path))!, false);
        var handle = CreateFileW(path, access, share, IntPtr.Zero, disposition, 0x00200000, IntPtr.Zero);
        if (handle.IsInvalid)
        {
            int error = Marshal.GetLastWin32Error();
            handle.Dispose();
            throw new Win32Exception(error, "Telemetry file open failed.");
        }
        try
        {
            if (!GetFileInformationByHandle(handle, out var info))
                throw new Win32Exception(Marshal.GetLastWin32Error(), "Telemetry file identity unavailable.");
            if ((info.Attributes & (0x400u | 0x10u)) != 0 || info.Links != 1)
                throw new IOException("Unsafe telemetry file identity.");
            return handle;
        }
        catch { handle.Dispose(); throw; }
    }

    internal static FileStream OpenWrite(string path, bool exclusive, bool createNew = false)
    {
        var handle = OpenChecked(path, 0xC0000000, exclusive ? 0u : 1u, createNew ? 1u : 4u /* OPEN_ALWAYS */);
        try { return new FileStream(handle, FileAccess.ReadWrite); }
        catch { handle.Dispose(); throw; }
    }

    internal static void CheckExistingFile(string path)
    {
        // File.Exists hides dangling links and access failures; inspect via native open.
        try { using var handle = OpenChecked(path, 0x80, 7, 3); }
        catch (Win32Exception ex) when (ex.NativeErrorCode == 2) { }
    }

    internal static void AtomicWrite(string path, byte[] bytes)
    {
        CheckExistingFile(path);
        string temporary = path + ".tmp";
        // Single writer owns the lease: reclaim only the fixed, checked temporary file.
        CheckExistingFile(temporary);
        File.Delete(temporary);
        bool owned = false;
        try
        {
            using (var stream = OpenWrite(temporary, true, createNew: true))
            {
                owned = true;
                stream.Write(bytes);
                stream.Flush(flushToDisk: true);
            }
            for (int attempt = 0; ; attempt++)
            {
                CheckExistingFile(path);
                try { File.Move(temporary, path, true); owned = false; return; }
                catch (Exception ex) when (attempt < 4 && (ex is IOException || ex is UnauthorizedAccessException))
                { Thread.Sleep(50); }
            }
        }
        finally
        {
            if (owned)
            {
                // Cleanup only our owned fixed temp in the protected tree.
                try { CheckExistingFile(temporary); File.Delete(temporary); } catch { }
            }
        }
    }
}
