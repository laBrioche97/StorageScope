import Darwin
import Foundation

/// Which programs hold a file, a working directory or an executable open. Read from
/// the kernel without launching any tool; other accounts' files stay invisible.
public struct OpenFileSnapshot: Sendable {
    public struct Use: Hashable, Sendable {
        public let path: String
        public let process: String
        public init(path: String, process: String) { self.path = path; self.process = process }
    }

    private let uses: Set<Use>
    public init(uses: Set<Use>) { self.uses = uses }

    /// Names of the programs using the item itself or anything inside it.
    public func processes(using url: URL) -> [String] {
        let target = Self.canonical(url.path)
        return Set(uses.lazy.filter { $0.path == target || $0.path.hasPrefix(target + "/") }.map(\.process))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func canonical(_ path: String) -> String {
        let data = "/System/Volumes/Data"
        return path.hasPrefix(data + "/") ? String(path.dropFirst(data.count)) : path
    }
}

public enum OpenFileInspector {
    public static func snapshot() -> OpenFileSnapshot {
        let capacity = max(1_024, Int(proc_listallpids(nil, 0)) + 256)
        var identifiers = [pid_t](repeating: 0, count: capacity)
        let count = proc_listallpids(&identifiers, Int32(capacity * MemoryLayout<pid_t>.stride))
        var uses = Set<OpenFileSnapshot.Use>()
        for pid in identifiers.prefix(max(0, Int(count))) where pid > 0 && pid != getpid() {
            let executable = executablePath(pid)
            if let executable, isPassingReader(executable) { continue }
            let name = executable.map(displayName) ?? "un programme"
            func record(_ path: String) {
                guard path.hasPrefix("/") else { return }
                uses.insert(.init(path: OpenFileSnapshot.canonical(path), process: name))
            }
            if let executable { record(executable) }
            var directories = proc_vnodepathinfo()
            let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &directories, size) == size {
                record(string(&directories.pvi_cdir.vip_path))
            }
            for descriptor in descriptors(pid) where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
                var info = vnode_fdinfowithpath()
                let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
                if proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size {
                    record(string(&info.pvip.vip_path))
                }
            }
        }
        return OpenFileSnapshot(uses: uses)
    }

    private static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
    }

    /// Spotlight, previews, the storage settings and backups read any folder in passing.
    /// Every other service counts: a mounted disk image or a virtual machine is a real use.
    static func isPassingReader(_ executable: String) -> Bool {
        guard ["/System/Library/", "/usr/libexec/", "/usr/sbin/"].contains(where: { executable.hasPrefix($0) }) else { return false }
        return ["mds", "mds_stores", "mdworker", "mdworker_shared", "mdbulkimport", "corespotlightd", "quicklookd", "QuickLookUIService",
                "com.apple.quicklook.ThumbnailsAgent", "StorageManagementService", "backupd", "revisiond"]
            .contains((executable as NSString).lastPathComponent)
    }

    /// `/Applications/Tool.app/Contents/MacOS/tool-helper` is shown as `Tool`.
    private static func displayName(_ executable: String) -> String {
        if let bundle = executable.split(separator: "/").first(where: { $0.hasSuffix(".app") }) { return String(bundle.dropLast(4)) }
        return (executable as NSString).lastPathComponent
    }

    private static func descriptors(_ pid: pid_t) -> [proc_fdinfo] {
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var list = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 16)
        let received = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &list, Int32(list.count * stride))
        return Array(list.prefix(max(0, Int(received)) / stride))
    }

    private static func string<T>(_ tuple: inout T) -> String {
        withUnsafeBytes(of: &tuple) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
