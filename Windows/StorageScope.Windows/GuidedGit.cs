using System.Buffers.Binary;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace StorageScope.Windows;

/// Read repository metadata without running Git, hooks, filters, or commands from
/// the working tree. A missing or ambiguous index must never authorize cleanup.
internal static class GuidedGit
{
    internal sealed record Project(string Path, string Remote, DateTime Activity);
    private sealed record Entry(string RelativePath, uint Size, uint Seconds);
    private static readonly UTF8Encoding StrictUtf8 = new(false, true);

    internal static string? WorkTree(string folder, string profile)
    {
        for (string? dir = folder; dir is not null && DeletionSafetyPolicy.IsWithin(dir, profile); dir = Path.GetDirectoryName(dir))
        {
            var marker = Path.Combine(dir, ".git");
            try { File.GetAttributes(marker); return dir; }
            catch (FileNotFoundException) { }
        }
        return null;
    }

    private static byte[] Read(string path, int limit)
    {
        GuidedFiles.RequireLocal(path);
        using var stream = File.OpenRead(path);
        if (stream.Length > limit) throw new IOException("Métadonnées Git trop volumineuses.");
        var bytes = new byte[(int)stream.Length];
        stream.ReadExactly(bytes);
        return bytes;
    }

    private static string Text(string path) => StrictUtf8.GetString(Read(path, 1024 * 1024)).Trim();

    internal static Project? Describe(string path)
    {
        try
        {
            GuidedFiles.RequireLocal(path);
            if (DeletionSafetyPolicy.ReadOnlyTraversalBlockReason(path) is not null) return null;
            var git = Path.Combine(path, ".git");
            var inOrigin = false;
            foreach (var raw in Text(Path.Combine(git, "config")).Split('\n'))
            {
                var line = raw.Trim();
                if (line.StartsWith('[')) inOrigin = line.Equals("[remote \"origin\"]", StringComparison.OrdinalIgnoreCase);
                var equal = line.IndexOf('=');
                if (!inOrigin || equal < 0 || !line[..equal].Trim().Equals("url", StringComparison.OrdinalIgnoreCase)) continue;
                var url = line[(equal + 1)..].Trim().Trim('"');
                if (!url.Contains("://") && url.Contains('@') && url.IndexOf(':') > url.IndexOf('@'))
                    url = "ssh://" + url.Replace(':', '/');
                if (!Uri.TryCreate(url, UriKind.Absolute, out var remote) || remote.Scheme is not ("https" or "http" or "ssh" or "git")
                    || remote.Host.Length == 0) return null;
                // Never retain user names, passwords, query parameters or fragments.
                var id = remote.Host + remote.AbsolutePath.TrimEnd('/');
                if (id.EndsWith(".git", StringComparison.OrdinalIgnoreCase)) id = id[..^4];
                var index = Path.Combine(git, "index");
                var log = Path.Combine(git, "logs", "HEAD");
                var activity = GuidedFiles.ExistsLocally(index) ? File.GetLastWriteTimeUtc(index) : DateTime.MinValue;
                if (GuidedFiles.ExistsLocally(log) && File.GetLastWriteTimeUtc(log) > activity) activity = File.GetLastWriteTimeUtc(log);
                return new(path, id, activity);
            }
        }
        catch (Exception error) when (GuidedFiles.Unavailable(error)) { }
        return null;
    }

    internal static bool Tracks(string root, string folder, CancellationToken token)
    {
        var prefix = Path.GetRelativePath(root, folder).Replace('\\', '/') + "/";
        return Entries(root, token).Any(entry => entry.RelativePath.StartsWith(prefix, StringComparison.OrdinalIgnoreCase));
    }

    internal static IEnumerable<GuidedCheck> Checks(string root, CancellationToken token)
    {
        var checks = new List<GuidedCheck>();
        try
        {
            var git = Path.Combine(root, ".git");
            var refs = new Dictionary<string, string>(StringComparer.Ordinal);
            var packed = Path.Combine(git, "packed-refs");
            if (GuidedFiles.ExistsLocally(packed))
                foreach (var line in Text(packed).Split('\n'))
                {
                    var pair = line.Trim().Split(' ', 2);
                    if (pair.Length == 2 && pair[1].StartsWith("refs/", StringComparison.Ordinal)) refs[pair[1]] = pair[0];
                }
            var directories = new Stack<string>();
            directories.Push(Path.Combine(git, "refs"));
            while (directories.TryPop(out var folder))
            {
                GuidedFiles.RequireLocal(folder);
                foreach (var path in Directory.EnumerateFileSystemEntries(folder))
                {
                    token.ThrowIfCancellationRequested();
                    if ((File.GetAttributes(path) & FileAttributes.Directory) != 0) directories.Push(path);
                    else refs[Path.GetRelativePath(git, path).Replace('\\', '/')] = Text(path);
                }
            }
            if (refs.ContainsKey("refs/stash"))
                checks.Add(new(GuidedCheckLevel.Blocking, "Des modifications sont mises de côté dans Git (« stash »)."));
            if (GuidedFiles.ExistsLocally(Path.Combine(git, "worktrees")))
                checks.Add(new(GuidedCheckLevel.Blocking, "D’autres dossiers de travail peuvent dépendre de cette copie."));
            var published = refs.Where(pair => pair.Key.StartsWith("refs/remotes/", StringComparison.Ordinal)).Select(pair => pair.Value).ToHashSet();
            var head = Text(Path.Combine(git, "HEAD"));
            if (head.StartsWith("ref: ", StringComparison.Ordinal)) head = refs.GetValueOrDefault(head[5..], "");
            if (!published.Contains(head) || refs.Any(pair => pair.Key.StartsWith("refs/heads/", StringComparison.Ordinal) && !published.Contains(pair.Value)))
                checks.Add(new(GuidedCheckLevel.Blocking, "Au moins une version locale ne correspond à aucune branche distante connue. Vérifiez le travail non envoyé."));

            foreach (var entry in Entries(root, token))
            {
                token.ThrowIfCancellationRequested();
                var path = Path.Combine(root, entry.RelativePath.Replace('/', '\\'));
                if (!GuidedFiles.ExistsLocally(path) || new FileInfo(path).Length != entry.Size ||
                    new DateTimeOffset(File.GetLastWriteTimeUtc(path)).ToUnixTimeSeconds() != entry.Seconds)
                {
                    checks.Add(new(GuidedCheckLevel.Blocking, "Des fichiers ont changé ou n’ont pas pu être comparés à l’index Git."));
                    break;
                }
            }
        }
        catch (Exception error) when (GuidedFiles.Unavailable(error))
        {
            checks.Add(new(GuidedCheckLevel.Blocking, "Le travail local de ce projet Git n’a pas pu être vérifié."));
        }
        return checks;
    }

    // DIRC versions 2–4. Reject unknown mandatory extensions, sparse/split
    // indexes, conflicts and invalid checksums instead of assuming an empty tree.
    private static List<Entry> Entries(string root, CancellationToken token)
    {
        var bytes = Read(Path.Combine(root, ".git", "index"), 64 * 1024 * 1024);
        var invalid = new IOException("L’index Git ne permet pas de vérifier que ce dossier ne contient aucun fichier suivi.");
        if (bytes.Length < 32 || !bytes.AsSpan(0, 4).SequenceEqual("DIRC"u8)) throw invalid;
        var digest = SHA1.HashData(bytes.AsSpan(0, bytes.Length - 20)).AsSpan().SequenceEqual(bytes.AsSpan(bytes.Length - 20)) ? 20
            : bytes.Length >= 44 && SHA256.HashData(bytes.AsSpan(0, bytes.Length - 32)).AsSpan().SequenceEqual(bytes.AsSpan(bytes.Length - 32)) ? 32 : 0;
        var end = bytes.Length - digest;
        int Word(int i) => BinaryPrimitives.ReadInt32BigEndian(bytes.AsSpan(i, 4));
        int version = Word(4), count = Word(8), offset = 12;
        if (digest == 0 || version is < 2 or > 4 || count < 0 || count > 500_000) throw invalid;
        var entries = new List<Entry>();
        byte[] previous = [];
        long remaining = 64 * 1024 * 1024;
        for (var i = 0; i < count; i++)
        {
            token.ThrowIfCancellationRequested();
            var start = offset;
            offset += 42 + digest;
            if (offset >= end || (Word(start + 24) & 0xF000) == 0x4000) throw invalid;
            var flags = BinaryPrimitives.ReadUInt16BigEndian(bytes.AsSpan(offset - 2, 2));
            if ((flags & 0x3000) != 0) throw invalid;
            if ((flags & 0x4000) != 0) offset += 2;
            if (offset >= end) throw invalid;
            var retained = 0;
            if (version == 4)
            {
                var value = bytes[offset++];
                var removed = value & 0x7f;
                while ((value & 0x80) != 0)
                {
                    if (offset >= end || removed > 32767) throw invalid;
                    value = bytes[offset++];
                    removed = ((removed + 1) << 7) + (value & 0x7f);
                }
                retained = previous.Length - removed;
                if (retained < 0) throw invalid;
            }
            var zero = Array.IndexOf(bytes, (byte)0, offset, end - offset);
            var length = zero - offset + retained;
            if (zero < 0 || length is < 1 or > 32767 || (remaining -= length) < 0) throw invalid;
            var encoded = new byte[length];
            previous.AsSpan(0, retained).CopyTo(encoded);
            bytes.AsSpan(offset, zero - offset).CopyTo(encoded.AsSpan(retained));
            var relative = StrictUtf8.GetString(encoded);
            if (relative.Contains('\\') || relative.Contains(':') || relative.Split('/').Any(part => part is "." or ".." or "")) throw invalid;
            entries.Add(new(relative, (uint)Word(start + 36), (uint)Word(start + 8)));
            previous = encoded;
            offset = version == 4 ? zero + 1 : start + ((zero - start) / 8 + 1) * 8;
        }
        while (offset < end)
        {
            if (end - offset < 8 || bytes[offset] is < (byte)'A' or > (byte)'Z') throw invalid;
            var size = Word(offset + 4);
            if (size < 0 || size > end - offset - 8) throw invalid;
            offset += size + 8;
        }
        if (offset != end) throw invalid;
        return entries;
    }
}
