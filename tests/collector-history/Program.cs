using System.Text;
using System.Text.Json;

var results = new List<object>();
byte[] Bytes(string value) => Encoding.UTF8.GetBytes(value);
string Text(MemoryStream stream) => Encoding.UTF8.GetString(stream.ToArray());
MemoryStream Seed(string value) { var stream = new MemoryStream(); stream.Write(Bytes(value)); return stream; }
void Test(string name, Action action)
{
    try { action(); results.Add(new { test = name, pass = true }); }
    catch (Exception ex) { results.Add(new { test = name, pass = false, error = ex.Message }); }
}
void Require(bool condition) { if (!condition) throw new Exception("Assertion failed."); }
void Fails<T>(Action action) where T : Exception
{
    try { action(); } catch (T) { return; }
    throw new Exception("Expected " + typeof(T).Name);
}
Test("append_complete_records", () =>
{
    using var stream = Seed("{\"a\":1}\n");
    var r = HistoryJournal.Append(stream, Bytes("{\"a\":2}\n"), 100);
    Require(r.Written && r.DiscardedTailBytes == 0 && Text(stream) == "{\"a\":1}\n{\"a\":2}\n");
});
Test("repair_incomplete_tail", () =>
{
    using var stream = Seed("{}\n{\"bad");
    var r = HistoryJournal.Append(stream, Bytes("{}\n"), 100);
    Require(r.Written && r.DiscardedTailBytes == 5 && Text(stream) == "{}\n{}\n");
});
Test("repair_tail_across_blocks", () =>
{
    using var stream = Seed("{}\n" + new string('x', 8193));
    var r = HistoryJournal.Append(stream, Bytes("{}\n"), 10000);
    Require(r.Written && r.DiscardedTailBytes == 8193 && Text(stream) == "{}\n{}\n");
});
Test("discard_uncommitted_first_record", () =>
{
    using var stream = Seed("{}");
    var r = HistoryJournal.Append(stream, Bytes("{}\n"), 100);
    Require(r.Written && r.DiscardedTailBytes == 2 && Text(stream) == "{}\n");
});
Test("exact_cap", () =>
{
    using var stream = Seed("{}\n");
    Require(HistoryJournal.Append(stream, Bytes("{}\n"), 6).Written && stream.Length == 6);
});
Test("cap_rejects_append", () =>
{
    using var stream = Seed("{}\n");
    Require(!HistoryJournal.Append(stream, Bytes("{}\n"), 5).Written && Text(stream) == "{}\n");
});
Test("oversized_existing_file_untouched", () =>
{
    using var stream = Seed("{}\npartial");
    Require(!HistoryJournal.Append(stream, Bytes("{}\n"), 6).Written && Text(stream) == "{}\npartial");
});
Test("reject_multiline_input", () =>
{
    using var stream = Seed("{}\n");
    Fails<ArgumentException>(() => HistoryJournal.Append(stream, Bytes("{}\n{}\n"), 100));
    Require(Text(stream) == "{}\n");
});
Test("utf8_suffix_boundary", () =>
{
    using var stream = Seed("{\"x\":\"ä\"}\n");
    stream.Write(new byte[] { 0xE2, 0x82 });
    var r = HistoryJournal.Append(stream, Bytes("{}\n"), 100);
    Require(r.Written && r.DiscardedTailBytes == 2 && Text(stream) == "{\"x\":\"ä\"}\n{}\n");
});
Test("rollback_partial_write", () =>
{
    using var stream = new FaultStream();
    stream.Write(Bytes("{}\n"));
    stream.FailWrite = true;
    Fails<IOException>(() => HistoryJournal.Append(stream, Bytes("{\"a\":2}\n"), 100));
    Require(Text(stream) == "{}\n");
    Require(HistoryJournal.Append(stream, Bytes("{}\n"), 100).Written && Text(stream) == "{}\n{}\n");
});
Test("rollback_flush_failure", () =>
{
    using var stream = new FaultStream();
    stream.Write(Bytes("{}\n"));
    stream.FailFlush = true;
    Fails<IOException>(() => HistoryJournal.Append(stream, Bytes("{}\n"), 100));
    Require(Text(stream) == "{}\n");
});
Test("rollback_failure_reported", () =>
{
    using var stream = new FaultStream();
    stream.Write(Bytes("{}\n"));
    stream.FailWrite = true;
    stream.FailTruncate = true;
    Fails<AggregateException>(() => HistoryJournal.Append(stream, Bytes("{}\n"), 100));
});
Test("file_stream_roundtrip", () =>
{
    string file = Path.Combine(Path.GetTempPath(), "pcdiag-history-" + Guid.NewGuid().ToString("N"));
    try
    {
        File.WriteAllText(file, "{}\npartial");
        using (var stream = new FileStream(file, FileMode.Open, FileAccess.ReadWrite, FileShare.Read))
        {
            var r = HistoryJournal.Append(stream, Bytes("{}\n"), 100);
            Require(r.Written && r.DiscardedTailBytes == 7);
        }
        Require(File.ReadAllText(file) == "{}\n{}\n");
    }
    finally { File.Delete(file); }
});
SafetyTests.Run(Test, Require);
Test("managed_location_shared_data", () => {
    string basePath = Path.GetFullPath(@"C:\Program Files");
    string root = Path.Combine(basePath, "PCDiagnostics-Deployment-Qualification-0123456789ab");
    string digest = new string('A', 64);
    var a = ManagedLocation.Resolve(Path.Combine(root, "payloads", digest, "collector"), basePath);
    var b = ManagedLocation.Resolve(Path.Combine(root, "payloads", new string('B', 64), "collector"), basePath);
    Require(a.Data == Path.Combine(root, "data") && a.Data == b.Data && a.Digest == digest && a.Digest != b.Digest);
});
Test("managed_location_rejects_legacy", () => Fails<IOException>(() => ManagedLocation.Resolve(@"C:\Program Files\PCDiagnostics", @"C:\Program Files")));
Test("managed_location_rejects_wrong_ancestor", () => Fails<IOException>(() => ManagedLocation.Resolve(Path.Combine(@"C:\Temp\PCDiagnostics-Deployment-Qualification-0123456789ab\payloads",new string('A',64),"collector"), @"C:\Program Files")));
Test("managed_location_rejects_bad_digest", () => Fails<IOException>(() => ManagedLocation.Resolve(@"C:\Program Files\PCDiagnostics-Deployment-Qualification-0123456789ab\payloads\bad\collector", @"C:\Program Files")));
Test("managed_location_rejects_nested_payload", () => Fails<IOException>(() => ManagedLocation.Resolve(Path.Combine(@"C:\Program Files\PCDiagnostics-Deployment-Qualification-0123456789ab\nested\payloads",new string('A',64),"collector"), @"C:\Program Files")));
Test("managed_location_stable_root", () => {
    string basePath = Path.GetFullPath(@"C:\Program Files");
    string root = Path.Combine(basePath, "PCDiagnostics-Managed");
    string digest = new string('A', 64);
    var result = ManagedLocation.Resolve(Path.Combine(root, "payloads", digest, "collector"), basePath);
    Require(result.Data == Path.Combine(root, "data") && result.Digest == digest);
});
Test("managed_location_rejects_stable_root_lookalike", () => Fails<IOException>(() => ManagedLocation.Resolve(Path.Combine(@"C:\Program Files\PCDiagnostics-Managed-Other\payloads",new string('A',64),"collector"), @"C:\Program Files")));
Test("managed_location_rejects_stable_root_wrong_ancestor", () => Fails<IOException>(() => ManagedLocation.Resolve(Path.Combine(@"C:\Temp\PCDiagnostics-Managed\payloads",new string('A',64),"collector"), @"C:\Program Files")));
string json = JsonSerializer.Serialize(results);
Console.WriteLine(json);
using var doc = JsonDocument.Parse(json);
return doc.RootElement.EnumerateArray().All(r => r.GetProperty("pass").GetBoolean()) ? 0 : 1;

sealed class FaultStream : MemoryStream
{
    internal bool FailWrite, FailFlush, FailTruncate;
    public override void Write(byte[] buffer, int offset, int count)
    {
        if (FailWrite)
        {
            FailWrite = false;
            base.Write(buffer, offset, Math.Min(2, count));
            throw new IOException("Synthetic partial write.");
        }
        base.Write(buffer, offset, count);
    }
    public override void Flush()
    {
        if (FailFlush) { FailFlush = false; throw new IOException("Synthetic flush failure."); }
        base.Flush();
    }
    public override void SetLength(long value)
    {
        if (FailTruncate) throw new IOException("Synthetic rollback failure.");
        base.SetLength(value);
    }
}
