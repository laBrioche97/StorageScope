import Darwin
import Foundation

/// What removing one item can give back, read from metadata only.
public struct ReclaimableSize: Hashable, Sendable {
    /// Blocks visible under the item, each hard-linked file counted once.
    public var allocatedBytes: Int64 = 0
    /// Same total without the files that another folder also links to: removing
    /// this item alone would not free them.
    public var reclaimableBytes: Int64 = 0
    public var fileCount = 0
    public var latestModification: Date?
    public var noteworthyCount = 0
    /// Largest files whose extension the caller asked about, bounded.
    public var noteworthy: [String] = []
    public var isComplete = true

    public var sharedBytes: Int64 { max(0, allocatedBytes - reclaimableBytes) }
    public init() {}
}

public enum ReclaimableMeasure {
    private struct LinkKey: Hashable { let device: dev_t; let inode: ino_t }
    private struct LinkedFile { var seen: UInt64; let expected: UInt64; let bytes: Int64 }

    /// What one walk found; several can be added together.
    private struct Tally: Sendable {
        var bytes: Int64 = 0
        var fileCount = 0
        var latest = 0
        var isComplete = true
        var linked: [LinkKey: LinkedFile] = [:]
        var noteworthyCount = 0
        var noteworthy: [(name: String, bytes: Int64)] = []

        mutating func add(_ other: Tally) {
            bytes = SaturatingArithmetic.addNonnegative(bytes, other.bytes)
            fileCount += other.fileCount
            latest = max(latest, other.latest)
            isComplete = isComplete && other.isComplete
            linked.merge(other.linked) { LinkedFile(seen: $0.seen + $1.seen, expected: $0.expected, bytes: $0.bytes) }
            noteworthyCount += other.noteworthyCount
            noteworthy += other.noteworthy
            keepLargest()
        }
        mutating func keepLargest() { noteworthy = Array(noteworthy.sorted { $0.bytes > $1.bytes }.prefix(3)) }
    }

    private final class Shared: @unchecked Sendable {
        private let lock = NSLock()
        private var tally: Tally
        private var stopped = false
        init(_ tally: Tally) { self.tally = tally }
        func add(_ other: Tally) { lock.withLock { tally.add(other) } }
        func stop() { lock.withLock { stopped = true } }
        var isStopped: Bool { lock.withLock { stopped } }
        var total: Tally { lock.withLock { tally } }
    }

    /// Never opens a file, follows a link or leaves the volume.
    public static func measure(_ url: URL, noteworthyExtensions: Set<String> = []) -> ReclaimableSize {
        // The first levels give independent folders, then read at the same time: a
        // large tool holds tens of thousands of folders.
        let (top, folders) = walk(url.path, noteworthyExtensions: noteworthyExtensions, splitLevel: 2) { Task.isCancelled }
        let shared = Shared(top)
        if !folders.isEmpty {
            DispatchQueue.concurrentPerform(iterations: folders.count) { index in
                // Only the calling thread belongs to the task and hears its cancellation.
                shared.add(walk(folders[index], noteworthyExtensions: noteworthyExtensions, splitLevel: nil) {
                    if Task.isCancelled { shared.stop() }
                    return shared.isStopped
                }.tally)
            }
        }
        let tally = shared.total
        var result = ReclaimableSize()
        result.allocatedBytes = tally.bytes
        result.reclaimableBytes = tally.bytes
        for file in tally.linked.values {
            result.allocatedBytes = SaturatingArithmetic.addNonnegative(result.allocatedBytes, file.bytes)
            if file.seen >= file.expected { result.reclaimableBytes = SaturatingArithmetic.addNonnegative(result.reclaimableBytes, file.bytes) }
        }
        result.fileCount = tally.fileCount
        result.isComplete = tally.isComplete
        result.latestModification = tally.latest > 0 ? Date(timeIntervalSince1970: TimeInterval(tally.latest)) : nil
        result.noteworthyCount = tally.noteworthyCount
        result.noteworthy = tally.noteworthy.map(\.name)
        return result
    }

    /// Folders at `splitLevel` are returned instead of being read.
    private static func walk(_ root: String, noteworthyExtensions: Set<String>, splitLevel: Int16?, isCancelled: () -> Bool) -> (tally: Tally, folders: [String]) {
        var tally = Tally()
        var folders: [String] = []
        var device: dev_t?
        guard let path = strdup(root) else { tally.isComplete = false; return (tally, []) }
        defer { free(path) }
        var arguments: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let stream = fts_open(&arguments, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else {
            tally.isComplete = false
            return (tally, [])
        }
        defer { fts_close(stream) }

        var visited = 0
        while let entry = fts_read(stream) {
            visited += 1
            if visited.isMultiple(of: 512) || visited == 1, isCancelled() { tally.isComplete = false; break }
            switch Int32(entry.pointee.fts_info) {
            case FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT:
                guard let info = entry.pointee.fts_statp?.pointee else { tally.isComplete = false; continue }
                let bytes = Int64(info.st_blocks) * 512
                tally.fileCount += 1
                tally.latest = max(tally.latest, info.st_mtimespec.tv_sec)
                if info.st_nlink > 1 {
                    let key = LinkKey(device: info.st_dev, inode: info.st_ino)
                    if tally.linked[key] != nil { tally.linked[key]?.seen += 1; continue }
                    tally.linked[key] = LinkedFile(seen: 1, expected: UInt64(info.st_nlink), bytes: bytes)
                } else {
                    tally.bytes = SaturatingArithmetic.addNonnegative(tally.bytes, bytes)
                }
                if !noteworthyExtensions.isEmpty {
                    let name = String(cString: entry.pointee.fts_path)
                    if noteworthyExtensions.contains((name as NSString).pathExtension.lowercased()) {
                        tally.noteworthyCount += 1
                        tally.noteworthy.append(((name as NSString).lastPathComponent, bytes))
                        if tally.noteworthy.count > 64 { tally.keepLargest() }
                    }
                }
            case FTS_D:
                guard let info = entry.pointee.fts_statp?.pointee else { continue }
                if device == nil { device = info.st_dev }
                if CloudPlaceholders.isPlaceholder(info) {
                    // Kept only in the cloud: nothing to free here, and nothing to download.
                    fts_set(stream, entry, FTS_SKIP)
                } else if let splitLevel, entry.pointee.fts_level == splitLevel {
                    fts_set(stream, entry, FTS_SKIP)
                    if info.st_dev == device { folders.append(String(cString: entry.pointee.fts_path)) }
                }
            case FTS_DNR, FTS_ERR, FTS_NS:
                tally.isComplete = false
            default:
                break
            }
        }
        tally.keepLargest()
        return (tally, folders)
    }
}
