import CryptoKit
import Darwin
import Foundation

/// What a Git working copy holds that may exist nowhere else. Everything is read
/// directly from the repository files: no tool is launched and nothing is written.
public struct GitRepositoryState: Sendable {
    struct Entry: Sendable {
        let path: String
        let seconds: UInt32
        let nanoseconds: UInt32
        let size: UInt32
        let mode: UInt32
        let digest: Data
        let isSkipped: Bool
    }

    public let workTree: URL
    /// `host/owner/project`, always without credentials.
    public let remote: String?
    public let branch: String?
    public let lastActivity: Date?
    /// False for formats this reader does not know; callers must then stay cautious.
    public let isReadable: Bool
    /// Local branches whose latest commit was never seen on a remote.
    public let unpublishedBranches: [String]
    public let hasStash: Bool
    public let linkedWorkTrees: Int
    let entries: [Entry]

    public var trackedFileCount: Int { entries.count }

    public func trackedFileCount(under directory: URL) -> Int {
        guard let relative = relativePath(directory) else { return 0 }
        return entries.reduce(0) { $0 + ($1.path == relative || $1.path.hasPrefix(relative + "/") ? 1 : 0) }
    }

    /// True only for a plain rule naming this folder, in the project's own ignore files.
    public func ignores(_ directory: URL) -> Bool {
        guard let relative = relativePath(directory) else { return false }
        var files = [(url: workTree.appendingPathComponent(".git/info/exclude"), base: "")]
        var parent = directory.deletingLastPathComponent()
        while parent.path == workTree.path || parent.path.hasPrefix(workTree.path + "/") {
            files.append((parent.appendingPathComponent(".gitignore"), relativePath(parent) ?? ""))
            if parent.path == workTree.path { break }
            parent.deleteLastPathComponent()
        }
        var ignored = false
        for file in files {
            guard let text = try? String(contentsOf: file.url, encoding: .utf8) else { continue }
            let local = file.base.isEmpty ? relative : String(relative.dropFirst(file.base.count + 1))
            for raw in text.split(whereSeparator: \.isNewline) {
                var rule = raw.trimmingCharacters(in: .whitespaces)
                guard !rule.isEmpty, !rule.hasPrefix("#") else { continue }
                let restores = rule.hasPrefix("!")
                if restores { rule.removeFirst() }
                let anchored = rule.hasPrefix("/")
                if anchored { rule.removeFirst() }
                if rule.hasPrefix("**/") { rule.removeFirst(3) }
                // A restored file means that the folder also holds something wanted.
                if restores {
                    if rule == local || rule.hasPrefix(local + "/") { return false }
                    continue
                }
                for suffix in ["/**", "/*", "/"] where rule.hasSuffix(suffix) { rule.removeLast(suffix.count); break }
                if rule == local || (!anchored && !rule.contains("/") && rule == directory.lastPathComponent) { ignored = true }
            }
        }
        return ignored
    }

    public struct Changes: Sendable {
        public let modified: Int
        /// Files too large to compare within the reading budget.
        public let unverified: Int
        public let examples: [String]
    }

    /// Same rule as Git: size and date first, then content when only the date differs
    /// (a copied project keeps its files but not always their dates).
    public func changes(readingBudget: Int64 = 512 * 1_048_576) -> Changes {
        var modified = 0, unverified = 0, examples: [String] = [], budget = readingBudget
        for entry in entries where !entry.isSkipped {
            if Task.isCancelled { unverified += 1; break }
            let kind = entry.mode & 0o170000
            guard kind != 0o160000 else { continue } // Submodule, checked as its own project.
            let url = workTree.appendingPathComponent(entry.path)
            var info = stat()
            var differs = lstat(url.path, &info) != 0
            if !differs {
                let isLink = info.st_mode & S_IFMT == S_IFLNK
                differs = isLink != (kind == 0o120000) || UInt32(truncatingIfNeeded: info.st_size) != entry.size
                let sameDate = UInt32(truncatingIfNeeded: info.st_mtimespec.tv_sec) == entry.seconds
                    && (entry.nanoseconds == 0 || UInt32(truncatingIfNeeded: info.st_mtimespec.tv_nsec) == entry.nanoseconds)
                if !differs, !sameDate, !isLink {
                    guard info.st_size <= budget, !CloudPlaceholders.isPlaceholder(info) else { unverified += 1; continue }
                    budget -= info.st_size
                    differs = Self.digest(of: url, sha256: entry.digest.count == 32) != entry.digest
                }
            }
            if differs { modified += 1; if examples.count < 3 { examples.append(entry.path) } }
        }
        return Changes(modified: modified, unverified: unverified, examples: examples)
    }

    private func relativePath(_ url: URL) -> String? {
        guard url.path.hasPrefix(workTree.path + "/") else { return nil }
        return String(url.path.dropFirst(workTree.path.count + 1))
    }

    private static func digest(of url: URL, sha256: Bool) -> Data? {
        guard let content = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let header = Data("blob \(content.count)\0".utf8)
        if sha256 {
            var hash = SHA256(); hash.update(data: header); hash.update(data: content)
            return Data(hash.finalize())
        }
        var hash = Insecure.SHA1(); hash.update(data: header); hash.update(data: content)
        return Data(hash.finalize())
    }
}

public enum GitRepositoryInspector {
    /// Closest project that contains `url`, without ever looking above `limit`.
    public static func workTree(containing url: URL, below limit: URL) -> URL? {
        var directory = url
        while directory.path.hasPrefix(limit.path + "/") {
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git").path) { return directory }
            directory.deleteLastPathComponent()
        }
        return nil
    }

    public static func inspect(_ workTree: URL) -> GitRepositoryState? {
        guard let folders = gitDirectories(workTree) else { return nil }
        let config = parseConfig(folders.common.appendingPathComponent("config"))
        let sha256 = config["extensions.objectformat"]?.lowercased() == "sha256"
        let index = folders.own.appendingPathComponent("index")
        let entries: [GitRepositoryState.Entry]? = FileManager.default.fileExists(atPath: index.path)
            ? (try? Data(contentsOf: index, options: .mappedIfSafe)).flatMap { parseIndex($0, digestLength: sha256 ? 32 : 20) }
            : []
        let head = (try? String(contentsOf: folders.own.appendingPathComponent("HEAD"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let usesReftable = config["extensions.refstorage"] != nil
            || FileManager.default.fileExists(atPath: folders.common.appendingPathComponent("reftable").path)
        let references = usesReftable ? [:] : readReferences(folders.common)

        var published = Set(references.filter { $0.key.hasPrefix("refs/remotes/") }.values)
        published.formUnion(remoteHistory(folders.common))
        var unpublished = references
            .filter { $0.key.hasPrefix("refs/heads/") && !published.contains($0.value) }
            .map { String($0.key.dropFirst("refs/heads/".count)) }.sorted()
        let branch = head.flatMap { $0.hasPrefix("ref: refs/heads/") ? String($0.dropFirst("ref: refs/heads/".count)) : nil }
        if branch == nil, let head, !head.hasPrefix("ref:"), !published.contains(head),
           !references.contains(where: { $0.key.hasPrefix("refs/heads/") && $0.value == head }) {
            unpublished.append("version isolée " + head.prefix(8))
        }
        let worktrees = (try? FileManager.default.contentsOfDirectory(atPath: folders.common.appendingPathComponent("worktrees").path))?.count ?? 0
        let remoteKey = config.keys.contains("remote.origin.url") ? "remote.origin.url"
            : config.keys.filter { $0.hasPrefix("remote.") && $0.hasSuffix(".url") }.sorted().first
        return GitRepositoryState(
            workTree: workTree,
            remote: remoteKey.flatMap { config[$0] }.map(displayRemote),
            branch: branch,
            lastActivity: [folders.own.appendingPathComponent("logs/HEAD"), index].compactMap(modificationDate).max(),
            isReadable: entries != nil && !usesReftable && head != nil,
            unpublishedBranches: unpublished,
            hasStash: references["refs/stash"] != nil,
            linkedWorkTrees: folders.own.path == folders.common.path ? worktrees : 0,
            entries: entries ?? []
        )
    }

    /// `.git` is a folder, or a one-line file for a linked working copy.
    private static func gitDirectories(_ workTree: URL) -> (own: URL, common: URL)? {
        let marker = workTree.appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: marker.path, isDirectory: &isDirectory) else { return nil }
        var own = marker
        if !isDirectory.boolValue {
            guard let text = try? String(contentsOf: marker, encoding: .utf8), text.hasPrefix("gitdir:") else { return nil }
            own = resolve(text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines), from: workTree)
        }
        var common = own
        if let text = try? String(contentsOf: own.appendingPathComponent("commondir"), encoding: .utf8) {
            common = resolve(text.trimmingCharacters(in: .whitespacesAndNewlines), from: own)
        }
        guard FileManager.default.fileExists(atPath: own.appendingPathComponent("HEAD").path) else { return nil }
        return (own, common)
    }

    private static func resolve(_ path: String, from base: URL) -> URL {
        (path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appendingPathComponent(path)).standardized
    }

    private static func modificationDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private static func parseConfig(_ url: URL) -> [String: String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var section = "", values: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("["), let end = line.lastIndex(of: "]") {
                let name = line[line.index(after: line.startIndex)..<end]
                let parts = name.split(separator: " ", maxSplits: 1).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"")) }
                section = parts.count == 2 ? parts[0].lowercased() + "." + parts[1] : name.lowercased()
            } else if let equal = line.firstIndex(of: "="), !line.hasPrefix("#"), !line.hasPrefix(";") {
                let key = section + "." + line[..<equal].trimmingCharacters(in: .whitespaces).lowercased()
                if values[key] == nil { values[key] = line[line.index(after: equal)...].trimmingCharacters(in: CharacterSet(charactersIn: " \"\t")) }
            }
        }
        return values
    }

    /// An address may embed a password or a token: only host and path are kept.
    static func displayRemote(_ address: String) -> String {
        var value = address
        if let scheme = value.range(of: "://") {
            value = String(value[scheme.upperBound...])
            let host = value.prefix { $0 != "/" }
            if let at = host.lastIndex(of: "@") { value = String(value[value.index(after: at)...]) }
        } else if !value.hasPrefix("/"), let colon = value.firstIndex(of: ":") {
            let host = value[..<colon].split(separator: "@").last.map(String.init) ?? ""
            value = host + "/" + value[value.index(after: colon)...].drop { $0 == "/" }
        }
        while value.hasSuffix("/") { value.removeLast() }
        if value.hasSuffix(".git") { value.removeLast(4) }
        return value.lowercased()
    }

    private static func readReferences(_ common: URL) -> [String: String] {
        var values: [String: String] = [:]
        if let packed = try? String(contentsOf: common.appendingPathComponent("packed-refs"), encoding: .utf8) {
            for line in packed.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") && !line.hasPrefix("^") {
                let parts = line.split(separator: " ", maxSplits: 1)
                if parts.count == 2 { values[String(parts[1])] = String(parts[0]) }
            }
        }
        // Loose references are newer than packed ones.
        for (name, url) in files(below: common.appendingPathComponent("refs"), prefix: "refs/") {
            if let text = (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty, !text.hasPrefix("ref:") { values[name] = text }
        }
        return values
    }

    /// Every commit a remote branch was once seen at: a local branch left behind a
    /// remote that moved on has still been published.
    private static func remoteHistory(_ common: URL) -> Set<String> {
        var commits = Set<String>()
        for (_, url) in files(below: common.appendingPathComponent("logs/refs/remotes"), prefix: "") {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for line in text.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: " ", maxSplits: 2)
                if parts.count > 1 { commits.insert(String(parts[1])) }
            }
        }
        return commits
    }

    private static func files(below root: URL, prefix: String) -> [(String, URL)] {
        guard let enumerator = FileManager.default.enumerator(atPath: root.path) else { return [] }
        var found: [(String, URL)] = []
        for case let name as String in enumerator where enumerator.fileAttributes?[.type] as? FileAttributeType == .typeRegular {
            found.append((prefix + name, root.appendingPathComponent(name)))
        }
        return found
    }

    /// Git index, versions 2 to 4. Returns nil for split or sparse variants, whose
    /// list of files would be incomplete.
    static func parseIndex(_ data: Data, digestLength: Int) -> [GitRepositoryState.Entry]? {
        data.withUnsafeBytes { bytes -> [GitRepositoryState.Entry]? in
            func word(_ offset: Int) -> UInt32? {
                guard offset >= 0, offset + 4 <= bytes.count else { return nil }
                return UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            func half(_ offset: Int) -> UInt16? {
                guard offset >= 0, offset + 2 <= bytes.count else { return nil }
                return UInt16(bigEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
            }
            guard word(0) == 0x44495243, let version = word(4), (2...4).contains(version), let count = word(8) else { return nil }
            var entries: [GitRepositoryState.Entry] = []
            entries.reserveCapacity(min(Int(count), 1_000_000))
            var offset = 12
            var previous: [UInt8] = []
            for _ in 0..<count {
                let start = offset
                guard let seconds = word(start + 8), let nanoseconds = word(start + 12), let mode = word(start + 24),
                      let size = word(start + 36), let flags = half(start + 40 + digestLength) else { return nil }
                guard mode & 0o170000 != 0o040000 else { return nil }
                offset = start + 42 + digestLength
                var isSkipped = false
                if version >= 3, flags & 0x4000 != 0 {
                    guard let extended = half(offset) else { return nil }
                    isSkipped = extended & 0x4000 != 0
                    offset += 2
                }
                var name: [UInt8] = []
                if version == 4 {
                    var removed = 0
                    guard offset < bytes.count else { return nil }
                    var byte = bytes[offset]; offset += 1
                    removed = Int(byte & 0x7f)
                    while byte & 0x80 != 0 {
                        guard offset < bytes.count, removed < 1 << 24 else { return nil }
                        byte = bytes[offset]; offset += 1
                        removed = ((removed + 1) << 7) | Int(byte & 0x7f)
                    }
                    guard removed <= previous.count else { return nil }
                    name = Array(previous.dropLast(removed))
                }
                guard let end = bytes[min(offset, bytes.count)...].firstIndex(of: 0) else { return nil }
                name.append(contentsOf: bytes[offset..<end])
                offset = version == 4 ? end + 1 : start + ((end - start) / 8 + 1) * 8
                previous = name
                entries.append(.init(path: String(decoding: name, as: UTF8.self), seconds: seconds, nanoseconds: nanoseconds,
                    size: size, mode: mode, digest: Data(bytes[(start + 40)..<(start + 40 + digestLength)]), isSkipped: isSkipped))
            }
            while offset + 8 <= bytes.count - digestLength, let signature = word(offset), let length = word(offset + 4) {
                if signature == 0x6c696e6b || signature == 0x73646972 { return nil } // "link", "sdir"
                offset += 8 + Int(length)
            }
            return entries
        }
    }
}
