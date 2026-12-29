import Darwin
import Foundation
import SQLite3
import StorageCore

/// Folders whose accents are written composed (NFC), decomposed (NFD) or both along one
/// path. Everything goes through POSIX calls: URL(fileURLWithPath:) decomposes accents,
/// and would silently create only the form that always worked.
private struct AccentedTree {
    static let composed = "V\u{E9}rit\u{E9}.tmp"
    static let decomposed = "De\u{301}compose\u{301}"
    static let nestedComposed = "Donn\u{E9}es"
    static let file = "t\u{E9}l\u{E9}.bin"
    static let folders = [
        composed, composed + "/" + decomposed, composed + "/" + decomposed + "/" + nestedComposed,
        decomposed, decomposed + "/" + composed, "plain", "plain/" + nestedComposed
    ]
    let root: String

    init(root: String) throws {
        self.root = root
        try Self.check(mkdir(root, 0o755), root)
        for (index, folder) in Self.folders.enumerated() {
            try Self.check(mkdir(path(folder), 0o755), folder)
            try write(folder + "/" + Self.file, bytes: 1_000 * (index + 1))
            try write(folder + "/ascii.bin", bytes: 1)
        }
    }

    func path(_ relative: String) -> String { root + "/" + relative }

    func write(_ relative: String, bytes: Int) throws {
        let descriptor = open(path(relative), O_CREAT | O_TRUNC | O_WRONLY, 0o644)
        try Self.check(descriptor, relative)
        defer { close(descriptor) }
        let data = [UInt8](repeating: 1, count: bytes)
        try expect(Darwin.write(descriptor, data, bytes) == bytes, "Écriture incomplète : \(relative)")
    }

    func remove(_ relative: String) throws { try Self.check(unlink(path(relative)), relative) }

    static func check(_ result: Int32, _ what: String) throws {
        guard result >= 0 else { throw ValidationError.failed("\(what) : \(String(cString: strerror(errno)))") }
    }

    /// The truth, read with readdir and lstat: name on disk -> bytes, folders included.
    func contents(_ relative: String) throws -> [String: Int64] {
        let base = relative.isEmpty ? root : path(relative)
        guard let handle = opendir(base) else { throw ValidationError.failed("Lecture impossible : \(base)") }
        defer { closedir(handle) }
        var result: [String: Int64] = [:]
        while let entry = readdir(handle) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self)) }
            if name == "." || name == ".." { continue }
            var info = stat()
            try Self.check(lstat(base + "/" + name, &info), name)
            if info.st_mode & S_IFMT == S_IFDIR {
                result[name] = try contents(relative.isEmpty ? name : relative + "/" + name).values.reduce(0, +)
            } else { result[name] = Int64(info.st_size) }
        }
        return result
    }

    /// Path as saved in the index -> path as written on the disk.
    var diskSpelling: [String: String] {
        var result: [String: String] = [:]
        for folder in Self.folders {
            for path in [path(folder), path(folder + "/" + Self.file), path(folder + "/ascii.bin")] { result[path] = path }
        }
        return result
    }

    func total() throws -> Int64 { try contents("").values.reduce(0, +) }

    /// Every folder of the index holds what the disk holds, whichever way it is named.
    func verify(_ store: DirectoryIndexStore, state: TreeIndexState?, _ step: String, folders: [String] = folders) async throws {
        for folder in [""] + folders {
            let expected = try contents(folder)
            let base = folder.isEmpty ? root : path(folder)
            for (form, name) in [("disque", base), ("NFC", base.precomposedStringWithCanonicalMapping), ("NFD", base.decomposedStringWithCanonicalMapping)] {
                let directory = try Self.url(preserving: name)
                let items = try await store.indexedChildren(of: directory) ?? []
                let found = Dictionary(items.map { ($0.name, $0.logicalSize) }, uniquingKeysWith: { first, _ in first })
                try expect(items.count == expected.count && found == expected,
                    "\(step) : contenu de « \(folder) » (\(form)) : \(items.map { "\($0.name)=\($0.logicalSize)" }.sorted()) au lieu de \(expected.map { "\($0.key)=\($0.value)" }.sorted())")
                let summary = try await store.summary(forPath: name)
                try expect(summary?.logicalSize == expected.values.reduce(0, +), "\(step) : taille de « \(folder) » (\(form)) : \(summary?.logicalSize ?? -1)")
            }
            var browsed: [String: Int64] = [:]
            for await event in DirectoryBrowserService(volumeID: store.volumeID, root: store.root, indexStore: store).browse(directory: URL(fileURLWithPath: base)) {
                if case .batch(_, let items) = event { for item in items { browsed[item.name] = item.logicalSize } }
            }
            try expect(browsed == expected, "\(step) : lecture directe de « \(folder) » : \(browsed)")
        }
        try expect(state?.snapshot.categoryReport.identifiedLogicalBytes == (try total()), "\(step) : aucun fichier compté deux fois ou oublié : \(state?.snapshot.categoryReport.identifiedLogicalBytes ?? -1) au lieu de \(try total())")
    }

    /// Keeps the bytes of the path, as FileManager's enumerator does.
    static func url(preserving path: String) throws -> URL {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: ";")
        guard let encoded = path.addingPercentEncoding(withAllowedCharacters: allowed), let url = URL(string: "file://" + encoded),
              url.path.utf8.elementsEqual(path.utf8) else { throw ValidationError.failed("Adresse non conservée : \(path)") }
        return url
    }
}

/// Direct access to the saved rows, to compare their bytes rather than their meaning.
private final class RawIndex {
    private var handle: OpaquePointer?
    init(_ url: URL) throws {
        try expect(sqlite3_open(url.path, &handle) == SQLITE_OK, "Ouverture directe de l’index impossible")
        sqlite3_busy_timeout(handle, 5_000)
    }
    deinit { sqlite3_close(handle) }

    func rows(_ sql: String) throws -> [[String]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw ValidationError.failed(String(cString: sqlite3_errmsg(handle))) }
        defer { sqlite3_finalize(statement) }
        var result: [[String]] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: result.append((0..<sqlite3_column_count(statement)).map { column in sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "" })
            case SQLITE_DONE: return result
            default: throw ValidationError.failed(String(cString: sqlite3_errmsg(handle)))
            }
        }
    }

    /// Puts back what versions up to 3.7.2 saved: the spelling of the disk in tree_items,
    /// including rows left behind by an update that did not find them.
    func restoreDiskSpelling(of tree: AccentedTree, ghost: String) throws -> Int {
        var changed = 0
        for row in try rows("SELECT path FROM tree_items") {
            guard let relative = tree.diskSpelling[row[0]], !relative.utf8.elementsEqual(row[0].utf8) else { continue }
            let parent = (relative as NSString).deletingLastPathComponent
            _ = try rows("UPDATE tree_items SET path = '\(relative)', parent_path = '\(parent)' WHERE path = '\(row[0])'")
            changed += 1
        }
        let parent = (ghost as NSString).deletingLastPathComponent
        _ = try rows("INSERT INTO tree_items SELECT generation, '\(ghost)', '\(parent)', is_directory, 4000, 4096, category, cleanup_candidate, metadata FROM tree_items WHERE path LIKE '%/plain/ascii.bin'")
        _ = try rows("DELETE FROM metadata WHERE key = 'path_key_generation'")
        return changed
    }

    /// Puts back what an external disk kept after its journal named its own root: the folder
    /// above it waits to be read, which no update can do, and folder totals were lost.
    func restoreFolderAbove(_ root: String) throws {
        let above = (root as NSString).deletingLastPathComponent
        guard let saved = try rows("SELECT value FROM metadata WHERE key = 'tree_state'").first?.first,
              var state = try JSONSerialization.jsonObject(with: Data(saved.utf8)) as? [String: Any], var snapshot = state["snapshot"] as? [String: Any],
              var progress = snapshot["progress"] as? [String: Any] else { throw ValidationError.failed("État enregistré illisible") }
        state["pending"] = [["directory": URL(fileURLWithPath: above, isDirectory: true).absoluteString, "recursive": true] as [String: Any]]
        snapshot["issues"] = [["id": UUID().uuidString, "path": above, "message": "Le dossier n’est plus accessible ou a été remplacé.", "isPermissionError": true] as [String: Any]]
        progress["permissionErrors"] = 1
        snapshot["progress"] = progress; state["snapshot"] = snapshot
        let text = String(decoding: try JSONSerialization.data(withJSONObject: state), as: UTF8.self).replacingOccurrences(of: "'", with: "''")
        _ = try rows("UPDATE metadata SET value = '\(text)' WHERE key = 'tree_state'")
        _ = try rows("UPDATE directories SET logical_size = 0, allocated_size = 0")
    }

    /// Both tables must name one folder with the same bytes.
    func expectOneForm(_ step: String) throws {
        let orphans = try rows("SELECT path FROM tree_items WHERE is_directory = 0 AND parent_path NOT IN (SELECT path FROM directories)")
        let folders = try rows("SELECT path FROM tree_items WHERE is_directory = 1 AND path NOT IN (SELECT path FROM directories) UNION ALL SELECT path FROM directories WHERE path NOT IN (SELECT path FROM tree_items)")
        try expect(orphans.isEmpty && folders.isEmpty, "\(step) : les deux tables n’écrivent pas les chemins de la même façon : \(orphans.count) fichiers et \(folders.count) dossiers isolés")
    }
}

private func withAccentedTree(_ body: (AccentedTree, String, URL) async throws -> Void) async throws {
    let name = ".StorageScope-Accents-" + UUID().uuidString
    let root = FileManager.default.currentDirectoryPath + "/" + name
    defer { try? FileManager.default.removeItem(atPath: root) }
    let database = try DirectoryIndexStore.defaultDatabaseURL(for: name, root: URL(fileURLWithPath: root))
    defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: database.path + suffix) } }
    let tree = try AccentedTree(root: root)
    for await _ in StorageScanner().scan(root: URL(fileURLWithPath: root), volumeID: name) {}
    try await body(tree, name, database)
}

func testAccentedFoldersInIndex() async throws {
    try await withAccentedTree { tree, volumeID, database in
        let root = URL(fileURLWithPath: tree.root)
        let store = try DirectoryIndexStore(volumeID: volumeID, root: root)
        try await tree.verify(store, state: try await store.treeState(), "Analyse")
        try RawIndex(database).expectOneForm("Analyse")

        // One change in each kind of folder: a new file, a removed one, a new size, a new folder.
        let deep = AccentedTree.composed + "/" + AccentedTree.decomposed + "/" + AccentedTree.nestedComposed
        try tree.write(AccentedTree.composed + "/ajout\u{E9}.bin", bytes: 5_000)
        try tree.remove(AccentedTree.decomposed + "/" + AccentedTree.composed + "/ascii.bin")
        try tree.write(deep + "/" + AccentedTree.file, bytes: 77_777)
        let added = "plain/" + AccentedTree.nestedComposed + "/Cr\u{E9}\u{E9}"
        try AccentedTree.check(mkdir(tree.path(added), 0o755), added)
        try tree.write(added + "/" + AccentedTree.file, bytes: 300)
        let state = try await awaitSynchronizedTree(root: root, volumeID: volumeID, expectedLogicalBytes: try tree.total())
        try await tree.verify(store, state: state, "Rattrapage", folders: AccentedTree.folders + [added])
        try RawIndex(database).expectOneForm("Rattrapage")

        // A folder that leaves the disk leaves no row behind, whatever its form.
        try FileManager.default.removeItem(atPath: tree.path(AccentedTree.composed))
        // Its files leave first; the journal announces the folder itself a moment later.
        let remaining = try tree.contents("").count
        let after = try await awaitSynchronizedTree(root: root, volumeID: volumeID, expectedLogicalBytes: try tree.total()) {
            try await store.indexedChildren(of: root)?.count == remaining
        }
        try await tree.verify(store, state: after, "Retrait", folders: [AccentedTree.decomposed, AccentedTree.decomposed + "/" + AccentedTree.composed, "plain", added])
        try RawIndex(database).expectOneForm("Retrait")
    }
}

func testAccentedFoldersInSavedIndex() async throws {
    for step in ["Ancien index", "Ancien index d’un disque externe"] { try await repairSavedIndex(step, folderAboveWaits: step.hasSuffix("externe")) }
}

private func repairSavedIndex(_ step: String, folderAboveWaits: Bool) async throws {
    try await withAccentedTree { tree, volumeID, database in
        let root = URL(fileURLWithPath: tree.root), raw = try RawIndex(database)
        let ghost = tree.path(AccentedTree.composed + "/disparu.bin")
        let changed = try raw.restoreDiskSpelling(of: tree, ghost: ghost)
        try expect(changed == 17, "L’index de départ doit reprendre l’écriture du disque : \(changed) lignes")
        if folderAboveWaits { try raw.restoreFolderAbove(tree.root) }
        let store = try DirectoryIndexStore(volumeID: volumeID, root: root)
        let composed = URL(fileURLWithPath: tree.path(AccentedTree.composed))
        let before = try await store.indexedChildren(of: composed)
        try expect(before?.isEmpty == true, "L’index de départ doit reproduire le dossier affiché vide")

        let scanID = try await store.treeState()?.snapshot.scanID
        let refused = try await store.unifyPathKeys(limit: 3)
        let untouched = try await store.indexedChildren(of: composed)
        try expect(!refused && untouched?.isEmpty == true, "Au-delà de la limite, l’index reste tel quel et une analyse est demandée")

        let state = try await awaitSynchronizedTree(root: root, volumeID: volumeID, expectedLogicalBytes: try tree.total()) {
            try await store.treeState()?.pending.isEmpty == true
        }
        try await tree.verify(store, state: state, step)
        try raw.expectOneForm(step)
        try expect(state.snapshot.issues.isEmpty && state.snapshot.progress.permissionErrors == 0, "\(step) : aucun emplacement inaccessible ne doit rester annoncé : \(state.snapshot.issues.map(\.path))")
        try expect(state.snapshot.scanID == scanID, "La réparation ne relance pas d’analyse complète")
        let done = try await store.unifyPathKeys(limit: 0)
        try expect(done, "Un index réparé n’est pas parcouru une seconde fois")
    }
}
