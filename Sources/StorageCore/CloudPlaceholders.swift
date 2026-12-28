import Darwin
import Foundation

/// iCloud and other services may keep only the name of a file or folder on the Mac.
/// Opening one makes macOS download it, and a scan would wait for the network, folder
/// after folder. StorageScope measures what is on this disk: it never asks for the rest.
public enum CloudPlaceholders {
    private static let policyIsSet = setiopolicy_np(
        IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0

    /// From now on the system answers with an error instead of downloading.
    @discardableResult public static func neverDownload() -> Bool { policyIsSet }

    static func isPlaceholder(_ info: stat) -> Bool { info.st_flags & UInt32(SF_DATALESS) != 0 }

    public static func isPlaceholder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && isPlaceholder(info)
    }
}
