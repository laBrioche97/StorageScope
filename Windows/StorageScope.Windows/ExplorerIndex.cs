using System.Collections.Immutable;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace StorageScope.Windows;

internal sealed partial class FolderIndex
{
    private FolderIndex(string root, ImmutableDictionary<string, long> sizes,
        ImmutableDictionary<string, string[]> children, bool partial)
    { Root = root; Sizes = sizes; _children = children; Partial = partial; }

    // Every event names a changed child. Re-read its immediate parent once per
    // batch and propagate the difference in memory. An event naming the volume
    // itself is a request to check its direct entries, never to rescan the disk.
    internal FolderIndex Refresh(IReadOnlyCollection<string> changes, CancellationToken token, IReadOnlySet<string>? removed = null)
    {
        var sizes = Sizes.ToBuilder();
        var children = _children.ToBuilder();
        var partial = Partial;
        var dirty = new HashSet<string>(PathComparer);
        foreach (var path in changes)
        {
            token.ThrowIfCancellationRequested();
            if (!DeletionSafetyPolicy.IsWithin(path, Root)) continue;
            var parent = PathComparer.Equals(path, Root) ? Root : Path.GetDirectoryName(path);
            while (parent is not null && !sizes.ContainsKey(parent)) parent = Path.GetDirectoryName(parent);
            if (parent is not null) dirty.Add(parent);
        }
        var options = new EnumerationOptions { IgnoreInaccessible = false, AttributesToSkip = ExplorerPaths.Remote };
        void Forget(string path)
        {
            var pending = new Stack<string>();
            pending.Push(path);
            while (pending.TryPop(out var entry))
            {
                token.ThrowIfCancellationRequested();
                if (children.TryGetValue(entry, out var nested)) foreach (var child in nested) pending.Push(child);
                children.Remove(entry);
                sizes.Remove(entry);
            }
        }
        long Read(string path, int depth)
        {
            token.ThrowIfCancellationRequested();
            if (depth > 256) throw new IOException("Dossier trop imbriqué pour l’actualisation.");
            ExplorerPaths.RequireLocal(path);
            long total = 0;
            var found = new HashSet<string>(PathComparer);
            foreach (var item in new DirectoryInfo(path).EnumerateFileSystemInfos("*", options))
            {
                token.ThrowIfCancellationRequested();
                if (item is FileInfo file)
                {
                    if (!ExplorerPaths.IsLink(file.FullName, file.Attributes)) total = checked(total + file.Length);
                }
                else if (item is DirectoryInfo directory && !ScanService.SkipDirectory(directory)) found.Add(directory.FullName);
            }
            // A directory can be replaced at the same path between two batches.
            if (children.TryGetValue(path, out var old))
                foreach (var child in old)
                    if (!found.Contains(child) || removed?.Contains(child) == true) Forget(child);
            foreach (var child in found)
            {
                if (!sizes.TryGetValue(child, out var bytes))
                {
                    try { bytes = Read(child, depth + 1); }
                    catch (Exception error) when (error is IOException or UnauthorizedAccessException)
                    { partial = true; sizes[child] = 0; }
                }
                total = checked(total + bytes);
            }
            if (found.Count > 0) children[path] = found.ToArray();
            else children.Remove(path);
            sizes[path] = total;
            return total;
        }
        foreach (var directory in dirty.OrderByDescending(path => path.Length))
        {
            token.ThrowIfCancellationRequested();
            if (!sizes.TryGetValue(directory, out var before)) continue;
            try
            {
                var difference = Read(directory, 0) - before;
                for (var parent = Path.GetDirectoryName(directory); parent is not null && sizes.TryGetValue(parent, out var size); parent = Path.GetDirectoryName(parent))
                    sizes[parent] = Math.Max(0, checked(size + difference));
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { partial = true; }
        }
        token.ThrowIfCancellationRequested();
        return new(Root, sizes.ToImmutable(), children.ToImmutable(), partial);
    }
}

// This local snapshot is for navigation only. It never restores cleanup
// candidates, authorizations or file identities across application launches.
internal sealed class ExplorerIndexStore(string directory)
{
    internal static readonly string DefaultDirectory =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "StorageScope", "ExplorerIndex");
    private static readonly UTF8Encoding Encoding = new(false, true);
    private const int Format = 1;
    internal string Location(string identity) =>
        Path.Combine(directory, Convert.ToHexString(SHA256.HashData(Encoding.GetBytes(identity))) + ".idx");

    internal void Save(string identity, FolderIndex index, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        Directory.CreateDirectory(directory);
        ExplorerPaths.RequireLocal(directory);
        var destination = Location(identity);
        var temporary = destination + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            using (var stream = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None, 65536))
            using (var writer = new BinaryWriter(stream, Encoding))
            {
                writer.Write(Format);
                writer.Write(identity);
                writer.Write(index.Partial);
                writer.Write(index.Sizes.Count);
                foreach (var (path, bytes) in index.Sizes)
                {
                    token.ThrowIfCancellationRequested();
                    writer.Write(Path.GetRelativePath(index.Root, path));
                    writer.Write(bytes);
                }
                writer.Flush();
                stream.Flush(true);
            }
            token.ThrowIfCancellationRequested();
            File.Move(temporary, destination, true);
        }
        finally { File.Delete(temporary); }
    }

    internal FolderIndex? Load(string identity, string root, CancellationToken token)
    {
        var path = Location(identity);
        try
        {
            token.ThrowIfCancellationRequested();
            ExplorerPaths.RequireLocal(path);
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete, 65536);
            using var reader = new BinaryReader(stream, Encoding);
            if (reader.ReadInt32() != Format || reader.ReadString() != identity) return null;
            var partial = reader.ReadBoolean();
            var count = reader.ReadInt32();
            if (count < 1 || count > 5_000_000 || count > stream.Length / 10) return null;
            var sizes = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
            for (int i = 0; i < count; ++i)
            {
                token.ThrowIfCancellationRequested();
                var relative = reader.ReadString();
                var bytes = reader.ReadInt64();
                if (bytes < 0 || relative.Length is 0 or > 32767 || Path.IsPathRooted(relative) || relative.Contains(':')) return null;
                var absolute = Path.GetFullPath(relative, root);
                if (!DeletionSafetyPolicy.IsWithin(absolute, root) || !sizes.TryAdd(absolute, bytes)) return null;
            }
            if (stream.Position != stream.Length || !sizes.ContainsKey(root)) return null;
            return new FolderIndex(root, sizes, partial);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or FormatException)
        { return null; }
    }
}
