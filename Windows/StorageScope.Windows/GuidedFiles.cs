using Microsoft.Win32.SafeHandles;
using System.IO;
using System.Runtime.InteropServices;

namespace StorageScope.Windows;

/// Metadata only. Never traverse a link or recall a file from a cloud provider.
internal static class GuidedFiles
{
    private const FileAttributes UnsafeAttributes = FileAttributes.ReparsePoint | ExplorerPaths.Remote;
    private static readonly string[] CloudFolders = ["OneDrive", "Dropbox", "iCloudDrive", "Google Drive", "kDrive"];
    private static readonly HashSet<string> Exports = new(StringComparer.OrdinalIgnoreCase)
        { ".msi", ".exe", ".msix", ".apk", ".aab", ".iso", ".appx", ".zip" };
    private static readonly HashSet<string> SigningFiles = new(StringComparer.OrdinalIgnoreCase)
        { ".p12", ".pfx", ".jks", ".keystore", ".pem", ".key" };

    internal static bool Unavailable(Exception error) => error is IOException or UnauthorizedAccessException
        or System.Security.SecurityException or ArgumentException or NotSupportedException;

    internal static void RequireLocal(string path)
    {
        if (!Path.IsPathFullyQualified(path) || path.StartsWith(@"\\", StringComparison.Ordinal) ||
            path.AsSpan(2).Contains(':') || !Path.GetFullPath(path).Equals(path, StringComparison.OrdinalIgnoreCase))
            throw new IOException("Chemin non local ou ambigu.");
        foreach (var key in new[] { "OneDrive", "OneDriveCommercial", "OneDriveConsumer" })
            if (Environment.GetEnvironmentVariable(key) is { Length: > 0 } root && DeletionSafetyPolicy.IsWithin(path, root))
                throw new IOException("Dossier synchronisé avec OneDrive. Vos autres appareils seraient aussi affectés.");
        var current = Path.GetPathRoot(path)!;
        foreach (var part in path[current.Length..].Split('\\', StringSplitOptions.RemoveEmptyEntries))
        {
            current = Path.Combine(current, part);
            RequireLocalPart(current);
        }
    }

    private static FileAttributes RequireLocalPart(string path)
    {
        var name = Path.GetFileName(path);
        if (CloudFolders.Contains(name, StringComparer.OrdinalIgnoreCase) || name.StartsWith("OneDrive - ", StringComparison.OrdinalIgnoreCase))
            throw new IOException("Dossier synchronisé. Vos autres appareils seraient aussi affectés.");
        var attributes = File.GetAttributes(path);
        if ((attributes & UnsafeAttributes) != 0)
            throw new IOException("Contenu synchronisé, lien ou jonction. Aucun téléchargement ni déplacement.");
        return attributes;
    }

    internal static bool ExistsLocally(string path)
    {
        try { RequireLocal(path); return true; }
        catch (Exception error) when (Unavailable(error)) { return false; }
    }

    internal sealed record Measure(long Bytes, DateTime Latest, string? Export);

    // Probe for conflicting readers, writers and delete handles, even if they accept
    // sharing. Release each handle immediately. No data stream is read or modified.
    internal static Measure Inspect(string root, CancellationToken token)
    {
        RequireLocal(root);
        var pending = new Stack<string>();
        pending.Push(root);
        long total = 0;
        var latest = DateTime.MinValue;
        string? export = null;
        while (pending.TryPop(out var path))
        {
            token.ThrowIfCancellationRequested();
            var attributes = RequireLocalPart(path);
            if (Path.GetFileName(path).Equals(".git", StringComparison.OrdinalIgnoreCase))
                throw new IOException("Ce dossier contient un projet Git. Vérifiez le travail local avant tout déplacement.");
            var modified = File.GetLastWriteTimeUtc(path);
            if (modified > latest) latest = modified;
            if ((attributes & FileAttributes.Directory) != 0)
            {
                foreach (var child in Directory.EnumerateFileSystemEntries(path))
                {
                    token.ThrowIfCancellationRequested();
                    pending.Push(child);
                }
                continue;
            }

            var extension = Path.GetExtension(path);
            if (SigningFiles.Contains(extension))
                throw new IOException("Une clé ou un certificat est présent. Conservez-en une copie sûre.");
            if (Exports.Contains(extension)) export ??= Path.GetFileName(path);
            var size = Allocated(path);
            total = size > long.MaxValue - total ? long.MaxValue : total + size;
        }
        return new(total, latest, export);
    }

    internal static long Allocated(string path, bool exclusive = true)
    {
        const uint openExisting = 3, openReparsePoint = 0x00200000, openNoRecall = 0x00100000, genericRead = 0x80000000;
        using var handle = CreateFileW(path, exclusive ? genericRead : 0, exclusive ? 0u : 7u, IntPtr.Zero,
            openExisting, openReparsePoint | openNoRecall, IntPtr.Zero);
        if (handle.IsInvalid || !GetFileInformationByHandleEx(handle, 1, out var info, (uint)Marshal.SizeOf<StandardInfo>()))
            throw new IOException($"« {Path.GetFileName(path)} » est utilisé par un programme ou inaccessible. Fermez le programme et relancez l’analyse.");
        if (info.NumberOfLinks > 1)
            throw new IOException("Un lien physique partage ces données avec un autre emplacement. Le gain d’espace ne peut pas être garanti.");
        return Math.Max(0, info.AllocationSize);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct StandardInfo
    {
        internal long AllocationSize, EndOfFile;
        internal uint NumberOfLinks;
        internal byte DeletePending, Directory;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(string path, uint access, uint share, IntPtr attributes, uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetFileInformationByHandleEx(SafeFileHandle file, int informationClass, out StandardInfo info, uint size);
}
