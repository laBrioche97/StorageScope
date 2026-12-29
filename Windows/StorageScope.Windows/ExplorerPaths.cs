using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace StorageScope.Windows;

internal static class ExplorerPaths
{
    // RECALL_ON_OPEN and RECALL_ON_DATA_ACCESS are not named by FileAttributes.
    internal const FileAttributes Remote = FileAttributes.Offline | (FileAttributes)0x00040000 | (FileAttributes)0x00400000;
    internal static bool IsOnlineOnly(FileAttributes attributes) => (attributes & Remote) != 0;

    // A hydrated OneDrive directory can also be a reparse point. Check its tag
    // without following it, opening a data stream or asking the provider to recall it.
    internal static bool IsLink(string path, FileAttributes attributes)
    {
        if ((attributes & FileAttributes.ReparsePoint) == 0) return false;
        using var handle = CreateFile(path, 0, 7, IntPtr.Zero, 3,
            0x02000000 | 0x00200000 | 0x00100000, IntPtr.Zero);
        return handle.IsInvalid || !GetFileInformationByHandleEx(handle, 9, out var info, 8)
            || (info.Tag & 0xFFFF0FFF) != 0x9000001A || IsOnlineOnly(info.Attributes);
    }

    // Check from the root down. A manually entered child can otherwise traverse
    // a junction or request a cloud listing before the final component is tested.
    internal static void RequireLocal(string path)
    {
        var full = Path.GetFullPath(path);
        if (full.StartsWith(@"\\", StringComparison.Ordinal))
            throw new IOException("Les chemins réseau ne sont pas parcourus.");
        var parts = new Stack<string>();
        for (var item = Path.TrimEndingDirectorySeparator(full); item is not null; item = Path.GetDirectoryName(item))
            parts.Push(item);
        foreach (var item in parts)
        {
            var attributes = File.GetAttributes(item);
            if (IsOnlineOnly(attributes)) throw new IOException("Cet élément est en ligne uniquement. Ouvrez-le dans l’Explorateur Windows pour le télécharger.");
            if (IsLink(item, attributes)) throw new IOException("Les liens et jonctions ne sont pas parcourus.");
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct TagInfo { public FileAttributes Attributes; public uint Tag; }
    [DllImport("kernel32.dll", EntryPoint = "CreateFileW", CharSet = CharSet.Unicode)]
    private static extern SafeFileHandle CreateFile(string path, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetFileInformationByHandleEx(SafeFileHandle file, int infoClass, out TagInfo info, uint size);
}
