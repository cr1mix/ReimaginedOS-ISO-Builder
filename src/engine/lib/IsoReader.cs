using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace ReimaginedOS.IsoBuilder
{
    public sealed class IsoEntry
    {
        public string Path;
        public bool IsFolder;
        public long Size;
        internal byte[] Inline;
        internal readonly List<long[]> Extents = new List<long[]>();
    }

    public sealed class IsoReader : IDisposable
    {
        private const int Sector = 2048;
        private readonly FileStream _file;
        private readonly long _partition;
        private readonly Dictionary<string, IsoEntry> _entries = new Dictionary<string, IsoEntry>(StringComparer.OrdinalIgnoreCase);

        public IEnumerable<IsoEntry> Entries { get { return _entries.Values; } }

        public IsoReader(string path)
        {
            _file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 16);
            try
            {
                var anchor = Block(256);
                if (Tag(anchor) != 2) throw new NotSupportedException("no UDF volume");
                long at = U32(anchor, 20), count = U32(anchor, 16) / Sector;
                long partition = -1, set = -1;
                for (var i = 0; i < count; i++)
                {
                    var d = Block(at + i);
                    var tag = Tag(d);
                    if (tag == 8) break;
                    if (tag == 5) partition = U32(d, 188);
                    if (tag != 6) continue;
                    if (U32(d, 212) != Sector || U32(d, 268) != 1 || d[440] != 1) throw new NotSupportedException("UDF layout");
                    set = U32(d, 252);
                }
                if (partition < 0 || set < 0) throw new InvalidDataException("The ISO is damaged: its table of contents can't be read.");
                _partition = partition;
                var files = Block(_partition + set);
                if (Tag(files) != 256) throw new InvalidDataException("The ISO is damaged: its table of contents can't be read.");
                Walk(Node(U32(files, 404), ""), 0);
            }
            catch { _file.Dispose(); throw; }
        }

        public IsoEntry Find(string path)
        {
            IsoEntry entry;
            return _entries.TryGetValue(path, out entry) ? entry : null;
        }

        public byte[] Read(IsoEntry entry, long offset, int count)
        {
            if (offset < 0 || offset + count > entry.Size) throw new InvalidDataException("The ISO is damaged: " + entry.Path + " is incomplete.");
            var result = new byte[count];
            var done = 0;
            Copy(entry, offset, count, delegate(byte[] buffer, int length) { Buffer.BlockCopy(buffer, 0, result, done, length); done += length; });
            return result;
        }

        public void Extract(IsoEntry entry, string target, Action<long> progress)
        {
            Directory.CreateDirectory(System.IO.Path.GetDirectoryName(target));
            using (var output = new FileStream(target, FileMode.Create, FileAccess.Write, FileShare.None, 1 << 16))
            {
                output.SetLength(entry.Size);
                Copy(entry, 0, entry.Size, delegate(byte[] buffer, int length) { output.Write(buffer, 0, length); if (progress != null) progress(length); });
            }
        }

        public void Dispose() { _file.Dispose(); }

        private void Copy(IsoEntry entry, long offset, long count, Action<byte[], int> write)
        {
            if (entry.Inline != null)
            {
                var part = new byte[count];
                Buffer.BlockCopy(entry.Inline, (int)offset, part, 0, (int)count);
                write(part, part.Length);
                return;
            }
            var chunk = new byte[4 << 20];
            foreach (var extent in entry.Extents)
            {
                if (count == 0) return;
                if (offset >= extent[1]) { offset -= extent[1]; continue; }
                var left = Math.Min(count, extent[1] - offset);
                count -= left;
                if (extent[0] >= 0) _file.Position = extent[0] + offset;
                offset = 0;
                while (left > 0)
                {
                    var want = (int)Math.Min(chunk.Length, left);
                    if (extent[0] < 0) Array.Clear(chunk, 0, want);
                    else Fill(chunk, want, entry.Path);
                    write(chunk, want);
                    left -= want;
                }
            }
            if (count > 0) throw new InvalidDataException("The ISO is damaged: " + entry.Path + " is incomplete.");
        }

        private void Fill(byte[] buffer, int count, string name)
        {
            var got = 0;
            while (got < count)
            {
                var read = _file.Read(buffer, got, count - got);
                if (read == 0) throw new InvalidDataException("The ISO is incomplete, so the download probably stopped early. Download it again." + (name == "" ? "" : " (" + name + ")"));
                got += read;
            }
        }

        private byte[] Block(long number)
        {
            var data = new byte[Sector];
            _file.Position = number * Sector;
            Fill(data, Sector, "");
            return data;
        }

        private IsoEntry Node(long block, string path)
        {
            var d = Block(_partition + block);
            var tag = Tag(d);
            if (tag != 261 && tag != 266) throw new InvalidDataException("The ISO is damaged: " + (path == "" ? "the main folder" : path) + " can't be read.");
            var start = tag == 261 ? 168 : 208;
            int attributes = (int)U32(d, start), length = (int)U32(d, start + 4), from = start + 8 + attributes, kind = d[34] & 7;
            var entry = new IsoEntry { Path = path, IsFolder = d[27] == 4, Size = (long)BitConverter.ToUInt64(d, 56) };
            if (kind == 3) { entry.Inline = new byte[entry.Size]; Buffer.BlockCopy(d, from, entry.Inline, 0, (int)entry.Size); return entry; }
            if (kind > 1) throw new NotSupportedException("UDF allocation");
            var step = kind == 0 ? 8 : 16;
            for (var i = from; i + step <= from + length; i += step)
            {
                var raw = U32(d, i);
                long size = raw & 0x3FFFFFFF, at = U32(d, i + 4);
                var type = raw >> 30;
                if (size == 0) break;
                if (type == 3)
                {
                    d = Block(_partition + at);
                    if (Tag(d) != 258) throw new InvalidDataException("The ISO is damaged: " + path + " can't be read.");
                    from = 24; length = (int)U32(d, 20); i = from - step;
                    continue;
                }
                entry.Extents.Add(new[] { type == 0 ? (_partition + at) * Sector : -1, size });
            }
            return entry;
        }

        private void Walk(IsoEntry folder, int depth)
        {
            if (depth > 32) throw new InvalidDataException("The ISO is damaged: its folders can't be read.");
            var d = Read(folder, 0, (int)folder.Size);
            for (var i = 0; i + 38 <= d.Length;)
            {
                if (Tag(d, i) != 257) throw new InvalidDataException("The ISO is damaged: the folder " + folder.Path + " can't be read.");
                int flags = d[i + 18], name = d[i + 19], extra = BitConverter.ToUInt16(d, i + 36), at = i + 38 + extra;
                if ((flags & 12) == 0 && name > 1)
                {
                    var text = (d[at] == 16 ? Encoding.BigEndianUnicode : Encoding.GetEncoding(28591)).GetString(d, at + 1, name - 1);
                    if (text.IndexOfAny(System.IO.Path.GetInvalidFileNameChars()) >= 0 || text == "..") throw new InvalidDataException("The ISO has a file name that Windows can't use.");
                    var entry = Node(U32(d, i + 24), folder.Path == "" ? text : folder.Path + "\\" + text);
                    _entries[entry.Path] = entry;
                    if (entry.IsFolder) Walk(entry, depth + 1);
                }
                i += (38 + extra + name + 3) & ~3;
            }
        }

        private static int Tag(byte[] d, int at = 0) { return BitConverter.ToUInt16(d, at); }
        private static uint U32(byte[] d, int at) { return BitConverter.ToUInt32(d, at); }
    }
}
