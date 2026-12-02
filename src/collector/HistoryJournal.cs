using System.IO;

internal readonly record struct HistoryAppendResult(bool Written, long DiscardedTailBytes);

internal static class HistoryJournal
{
    // One writer holds the file open. A newline is the record commit boundary.
    // Previously committed lines are never rewritten; only an incomplete suffix is removed.
    internal static HistoryAppendResult Append(Stream stream, byte[] record, long limit)
    {
        if (!stream.CanSeek || !stream.CanRead || !stream.CanWrite)
            throw new ArgumentException("Seekable read/write stream required.");
        if (record.Length == 0 || record[^1] != 10 ||
            Array.IndexOf(record, (byte)10) != record.Length - 1)
            throw new ArgumentException("Expected one newline-terminated record.");
        long original = stream.Length;
        if (original > limit) return new(false, 0); // refuse oversized legacy files
        long boundary = LastCompleteBoundary(stream, original);
        long discarded = original - boundary;
        if (discarded > 0)
        {
            stream.SetLength(boundary);
            Flush(stream);
        }
        if (record.LongLength > limit - boundary) return new(false, discarded);
        stream.Position = boundary;
        try
        {
            stream.Write(record, 0, record.Length);
            Flush(stream);
        }
        catch (Exception appendError)
        {
            try
            {
                stream.SetLength(boundary);
                Flush(stream);
            }
            catch (Exception rollbackError)
            {
                throw new AggregateException("History append and rollback failed.", appendError, rollbackError);
            }
            throw;
        }
        return new(true, discarded);
    }

    private static long LastCompleteBoundary(Stream stream, long length)
    {
        if (length == 0) return 0;
        stream.Position = length - 1;
        if (stream.ReadByte() == 10) return length;
        var buffer = new byte[4096];
        long end = length - 1;
        while (end > 0)
        {
            int count = (int)Math.Min(buffer.Length, end);
            long start = end - count;
            stream.Position = start;
            stream.ReadExactly(buffer.AsSpan(0, count));
            for (int i = count - 1; i >= 0; i--)
                if (buffer[i] == 10) return start + i + 1;
            end = start;
        }
        return 0;
    }

    private static void Flush(Stream stream)
    {
        if (stream is FileStream file) file.Flush(flushToDisk: true);
        else stream.Flush();
    }
}
