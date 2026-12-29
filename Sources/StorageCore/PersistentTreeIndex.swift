import Foundation
import Darwin
import SQLite3

public struct TreeIndexState: Codable, Sendable {
    public let generation: UUID
    public let checkpoint: JournalCheckpoint?
    public let snapshot: ScanSnapshot
    public let synchronizedAt: Date?
    public let pending: [TreeReplacement]
    public init(generation: UUID, checkpoint: JournalCheckpoint?, snapshot: ScanSnapshot, synchronizedAt: Date?, pending: [TreeReplacement] = []) {
        self.generation = generation; self.checkpoint = checkpoint; self.snapshot = snapshot; self.synchronizedAt = synchronizedAt; self.pending = pending
    }
}

public struct TreeReplacement: Codable, Sendable {
    public let directory: URL
    public let recursive: Bool
    public init(directory: URL, recursive: Bool) { self.directory = directory; self.recursive = recursive }
}

// Path, category and sizes already have indexed columns. Avoid encoding them a
// second time (including URL percent escaping) for every file in a large scan.
private struct TreeFileMetadata: Codable {
    let package: Bool
    let hidden: Bool
    let created: Date?
    let modified: Date?
    let identity: FileIdentity?
    let volumeUUID: String?
    let safety: SafetyLevel
    let known: Bool?
    init(_ item: FileSystemItem) {
        package = item.isPackage; hidden = item.isHidden; created = item.creationDate
        modified = item.modificationDate; identity = item.indexedIdentity; volumeUUID = item.indexedVolumeUUID; safety = item.safety; known = item.sizeIsKnown
    }
}

extension DirectoryIndexStore {
    private func prepareTreeTables() throws {
        try Self.execute("""
            CREATE TABLE IF NOT EXISTS tree_items (
                generation TEXT NOT NULL, path TEXT NOT NULL, parent_path TEXT NOT NULL,
                is_directory INTEGER NOT NULL, logical_size INTEGER NOT NULL, allocated_size INTEGER NOT NULL,
                category TEXT NOT NULL, cleanup_candidate INTEGER NOT NULL, metadata TEXT NOT NULL,
                PRIMARY KEY(generation, path)
            );
            CREATE INDEX IF NOT EXISTS tree_parent ON tree_items(generation, parent_path);
            CREATE INDEX IF NOT EXISTS tree_sizes ON tree_items(generation, is_directory, allocated_size DESC);
            DROP INDEX IF EXISTS tree_categories;
            CREATE INDEX IF NOT EXISTS tree_category_totals ON tree_items(generation, is_directory, category, allocated_size DESC, logical_size);
            CREATE INDEX IF NOT EXISTS tree_cleanup ON tree_items(generation) WHERE cleanup_candidate = 1;
            """, operation: "préparation de l’arborescence", database: requireDatabase())
    }

    public func beginTreeGeneration(_ generation: UUID) throws {
        try prepareTreeTables()
        // A database lease makes late writers from another task/process harmless.
        let db = try requireDatabase()
        try Self.execute("BEGIN IMMEDIATE", operation: "nouvelle génération temporaire", database: db)
        do {
            guard generation.uuidString != (try metadataValue("tree_generation")) else { throw DirectoryIndexError.unavailable }
            let statement = try Self.prepare("DELETE FROM tree_items WHERE generation < ?1 OR generation > ?1", operation: "nettoyage des générations temporaires", database: db)
            defer { sqlite3_finalize(statement) }
            try Self.bindText(try metadataValue("tree_generation") ?? "", at: 1, to: statement, database: db)
            try Self.stepDone(statement, operation: "nettoyage des générations temporaires", database: db)
            try setMetadata("tree_writer", value: generation.uuidString)
            try Self.execute("COMMIT", operation: "validation de la génération temporaire", database: db)
        } catch { try? Self.execute("ROLLBACK", operation: "annulation de la génération temporaire", database: db); throw error }
    }

    private func validateWriter(_ generation: UUID) throws {
        guard try metadataValue("tree_writer") == generation.uuidString else { throw DirectoryIndexError.unavailable }
    }

    public func discardTreeGeneration(_ generation: UUID) throws {
        guard generation.uuidString != (try metadataValue("tree_generation")) else { throw DirectoryIndexError.unavailable }
        let db = try requireDatabase()
        let stmt = try Self.prepare("DELETE FROM tree_items WHERE generation = ?", operation: "abandon du lot temporaire", database: db)
        defer { sqlite3_finalize(stmt) }
        try Self.bindText(generation.uuidString, at: 1, to: stmt, database: db)
        try Self.stepDone(stmt, operation: "abandon du lot temporaire", database: db)
    }

    public func appendTreeItems(_ items: [FileSystemItem], generation: UUID) throws {
        guard !items.isEmpty else { return }
        let db = try requireDatabase()
        let statement = try Self.prepare("INSERT OR REPLACE INTO tree_items VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)", operation: "écriture des fichiers", database: db)
        defer { sqlite3_finalize(statement) }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.withoutEscapingSlashes]
        let generationID = generation.uuidString
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        try Self.execute("BEGIN IMMEDIATE", operation: "lot de fichiers", database: db)
        do {
            try validateWriter(generation)
            for item in items {
                try Task.checkCancellation()
                try validatePath(item.url.path)
                guard !item.isSymbolicLink else { continue }
                let strings: [(Int32, String)] = [(1, generationID), (2, Self.pathKey(item.url.path)), (3, Self.pathKey(item.parentPath)), (7, item.category.rawValue), (9, String(decoding: try encoder.encode(TreeFileMetadata(item)), as: UTF8.self))]
                for (position, value) in strings { try Self.bindText(value, at: position, to: statement, database: db) }
                sqlite3_bind_int(statement, 4, item.isDirectory ? 1 : 0)
                sqlite3_bind_int64(statement, 5, item.logicalSize)
                sqlite3_bind_int64(statement, 6, item.allocatedSize)
                let cleanup = item.url.path.hasPrefix(home + "/Downloads/") || item.url.path.hasPrefix(home + "/Library/Logs/DiagnosticReports/") || ["package.json", "package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml", "bun.lock", "bun.lockb"].contains(item.name)
                sqlite3_bind_int(statement, 8, cleanup ? 1 : 0)
                try Self.stepDone(statement, operation: "écriture des fichiers", database: db)
                sqlite3_reset(statement); sqlite3_clear_bindings(statement)
            }
            try Self.execute("COMMIT", operation: "validation du lot", database: db)
        } catch {
            try? Self.execute("ROLLBACK", operation: "annulation du lot", database: db)
            throw error
        }
    }

    /// Keep only fully read replacements when another dirty subtree is denied.
    /// Direct-child metadata shared with a valid parent remains admissible; a
    /// partially read child's descendants never replace its previous full tree.
    public func retainStagedTreeItems(_ generation: UUID, for replacements: [TreeReplacement]) throws {
        let db = try requireDatabase()
        try Self.execute("BEGIN IMMEDIATE", operation: "isolation des sous-arbres lisibles", database: db)
        do {
            try validateWriter(generation)
            try Self.execute("CREATE TEMP TABLE IF NOT EXISTS staged_valid_paths(path TEXT PRIMARY KEY); DELETE FROM staged_valid_paths", operation: "préparation des chemins validés", database: db)
            for replacement in replacements {
                try Task.checkCancellation()
                let path = Self.pathKey(replacement.directory.path)
                try validatePath(path)
                // Two exact searches for a shallow folder: joined with OR, they read every staged row.
                let selection = "SELECT path FROM tree_items WHERE generation = ? AND "
                let query = replacement.recursive ? selection + Self.subtreePredicate : selection + "path = ? UNION ALL " + selection + "parent_path = ?"
                let statement = try Self.prepare("INSERT OR IGNORE INTO staged_valid_paths " + query, operation: "conservation des chemins validés", database: db)
                defer { sqlite3_finalize(statement) }
                let staged = generation.uuidString
                let arguments = replacement.recursive ? [staged] + Self.subtreeArguments(path) : [staged, path, staged, path]
                for (index, value) in arguments.enumerated() { try Self.bindText(value, at: Int32(index + 1), to: statement, database: db) }
                try Self.stepDone(statement, operation: "conservation des chemins validés", database: db)
            }
            let statement = try Self.prepare("DELETE FROM tree_items WHERE generation = ? AND path NOT IN (SELECT path FROM staged_valid_paths)", operation: "retrait des lectures partielles", database: db)
            defer { sqlite3_finalize(statement) }
            try Self.bindText(generation.uuidString, at: 1, to: statement, database: db)
            try Self.stepDone(statement, operation: "retrait des lectures partielles", database: db)
            sqlite3_reset(statement)
            try Self.execute("DROP TABLE staged_valid_paths", operation: "fin des chemins validés", database: db)
            try Self.execute("COMMIT", operation: "validation des sous-arbres lisibles", database: db)
        } catch { try? Self.execute("ROLLBACK", operation: "annulation des chemins validés", database: db); throw error }
    }

    public func completeTreeGeneration(_ generation: UUID, directories: [DirectorySummary], snapshot: ScanSnapshot, checkpoint: JournalCheckpoint?) throws {
        let db = try requireDatabase()
        try Task.checkCancellation()
        try Self.execute("BEGIN IMMEDIATE", operation: "publication de l’analyse", database: db)
        do {
            try validateWriter(generation)
            try replaceAll(directories, scanID: snapshot.scanID, indexVersion: Self.schemaVersion, transactional: false)
            try setMetadata("tree_generation", value: generation.uuidString)
            try setMetadata("path_key_generation", value: generation.uuidString)
            try saveTreeState(TreeIndexState(generation: generation, checkpoint: checkpoint, snapshot: snapshot, synchronizedAt: nil))
            try Task.checkCancellation()
            try Self.execute("COMMIT", operation: "publication de l’analyse", database: db)
        } catch { try? Self.execute("ROLLBACK", operation: "annulation de l’analyse", database: db); throw error }
    }

    public func treeState() throws -> TreeIndexState? {
        guard let value = try metadataValue("tree_state"), let data = value.data(using: .utf8) else { return nil }
        let state = try JSONDecoder().decode(TreeIndexState.self, from: data)
        guard state.pending.contains(where: { !contains($0.directory.path) }) else { return state }
        // Up to 3.7.2, an external disk could wait for the folder that contains it. No update
        // can read that folder, and it hid every folder waiting inside the disk.
        let pending = state.pending.map { contains($0.directory.path) ? $0 : TreeReplacement(directory: root, recursive: false) }
        return TreeIndexState(generation: state.generation, checkpoint: state.checkpoint, snapshot: state.snapshot, synchronizedAt: state.synchronizedAt, pending: PersistentScanSynchronizer.coalesce(pending))
    }

    private func saveTreeState(_ state: TreeIndexState) throws {
        try setMetadata("tree_state", value: String(decoding: JSONEncoder().encode(state), as: UTF8.self))
    }

    /// Indexes saved before `pathKey` hold accents as the disk writes them, so their folders
    /// could not be found. Rewrites those rows once, and asks for these folders to be read
    /// again: earlier updates may have missed their files, or counted them twice.
    /// Returns false when so many rows are concerned that a new scan is the better answer.
    public func unifyPathKeys(limit: Int = 50_000) throws -> Bool {
        let operation = "mise à jour des chemins accentués"
        guard let generation = try metadataValue("tree_generation"), try metadataValue("path_key_generation") != generation else { return true }
        let db = try requireDatabase()
        // Every path is looked at, which takes seconds on a full disk: other tasks may write
        // meanwhile. The bound on path makes SQLite walk the index of paths, not every row.
        let search = try Self.prepare("SELECT path, parent_path FROM tree_items WHERE generation = ? AND path > '' AND length(path) <> length(CAST(path AS BLOB))", operation: operation, database: db)
        defer { sqlite3_finalize(search) }
        try Self.bindText(generation, at: 1, to: search, database: db)
        var rows: [(path: String, parent: String)] = []
        while true {
            let code = sqlite3_step(search)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { throw DirectoryIndexError.sqlite(operation: operation, code: code, message: String(cString: sqlite3_errmsg(db))) }
            try Task.checkCancellation()
            let path = String(cString: sqlite3_column_text(search, 0))
            // Bytes, not characters: Swift finds both spellings equal.
            if Self.pathKey(path).utf8.elementsEqual(path.utf8) { continue }
            guard rows.count < limit else { return false }
            rows.append((path, String(cString: sqlite3_column_text(search, 1))))
        }
        sqlite3_reset(search)

        try Self.execute("BEGIN IMMEDIATE", operation: operation, database: db)
        do {
            guard try metadataValue("tree_generation") == generation else { throw DirectoryIndexError.unavailable }
            // A row already spelled the common way is more recent: it stays, the other one goes.
            let rename = try Self.prepare("UPDATE OR IGNORE tree_items SET path = ?, parent_path = ? WHERE generation = ? AND path = ?", operation: operation, database: db)
            defer { sqlite3_finalize(rename) }
            let remove = try Self.prepare("DELETE FROM tree_items WHERE generation = ? AND path = ?", operation: operation, database: db)
            defer { sqlite3_finalize(remove) }
            var folders = Set<String>()
            for row in rows {
                try Task.checkCancellation()
                let parent = Self.pathKey(row.parent)
                folders.insert(parent)
                for (index, value) in [Self.pathKey(row.path), parent, generation, row.path].enumerated() { try Self.bindText(value, at: Int32(index + 1), to: rename, database: db) }
                try Self.stepDone(rename, operation: operation, database: db)
                let renamed = sqlite3_changes(db) > 0
                sqlite3_reset(rename)
                if renamed { continue }
                for (index, value) in [generation, row.path].enumerated() { try Self.bindText(value, at: Int32(index + 1), to: remove, database: db) }
                try Self.stepDone(remove, operation: operation, database: db)
                sqlite3_reset(remove)
            }
            if !folders.isEmpty, let old = try treeState() {
                let again = folders.map { TreeReplacement(directory: URL(fileURLWithPath: $0, isDirectory: true), recursive: false) }
                try saveTreeState(TreeIndexState(generation: old.generation, checkpoint: old.checkpoint, snapshot: old.snapshot, synchronizedAt: old.synchronizedAt, pending: PersistentScanSynchronizer.coalesce(old.pending + again)))
            }
            try setMetadata("path_key_generation", value: generation)
            try Self.execute("COMMIT", operation: operation, database: db)
            return true
        } catch { try? Self.execute("ROLLBACK", operation: operation, database: db); throw error }
    }

    /// Complete children, including small files absent from all overview heaps.
    public func indexedChildren(of directory: URL, includeHidden: Bool = true) throws -> [FileSystemItem]? {
        let path = Self.pathKey(directory.path)
        try validatePath(path)
        guard let generation = try metadataValue("tree_generation") else { return nil }
        var items = try treeItems(generation: generation, predicate: "parent_path = ? AND path <> ?", arguments: [path, path])
        let totals = try summaries(forPaths: items.filter(\.isDirectory).map { $0.url.path })
        items = items.compactMap { item in
            guard includeHidden || !item.isHidden else { return nil }
            var item = item
            if item.isDirectory, let total = totals[item.url.path] {
                item.logicalSize = total.logicalSize; item.allocatedSize = total.allocatedSize; item.sizeIsKnown = true
            }
            return item
        }
        return items
    }

    private func treeItems(generation: String, predicate: String, arguments: [String] = [], suffix: String = "") throws -> [FileSystemItem] {
        let db = try requireDatabase()
        let stmt = try Self.prepare("SELECT path, logical_size, allocated_size, category, is_directory, metadata FROM tree_items WHERE generation = ? AND (\(predicate)) \(suffix)", operation: "lecture des fichiers indexés", database: db)
        defer { sqlite3_finalize(stmt) }
        for (i, value) in ([generation] + arguments).enumerated() { try Self.bindText(value, at: Int32(i + 1), to: stmt, database: db) }
        let decoder = JSONDecoder()
        var result: [FileSystemItem] = []
        while true {
            let code = sqlite3_step(stmt)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { throw DirectoryIndexError.sqlite(operation: "lecture de l’arborescence", code: code, message: String(cString: sqlite3_errmsg(db))) }
            try Task.checkCancellation()
            let path = String(cString: sqlite3_column_text(stmt, 0))
            guard let category = ItemCategory(rawValue: String(cString: sqlite3_column_text(stmt, 3))) else { throw DirectoryIndexError.unavailable }
            let text = String(cString: sqlite3_column_text(stmt, 5))
            let metadata = try decoder.decode(TreeFileMetadata.self, from: Data(text.utf8))
            result.append(FileSystemItem(url: URL(fileURLWithPath: path), logicalSize: sqlite3_column_int64(stmt, 1), allocatedSize: sqlite3_column_int64(stmt, 2), isDirectory: sqlite3_column_int(stmt, 4) != 0, isPackage: metadata.package, isHidden: metadata.hidden, creationDate: metadata.created, modificationDate: metadata.modified, category: category, safety: metadata.safety, sizeIsKnown: metadata.known, indexedIdentity: metadata.identity, indexedVolumeUUID: metadata.volumeUUID))
        }
        return result
    }

    /// The file-system reads were staged outside this transaction. Readers see the old
    /// tree until its replacements, ancestor totals and journal cursor commit together.
    public func applyTreeChanges(staged: UUID, replacements: [TreeReplacement], checkpoint: JournalCheckpoint, issues: [ScanIssue], pending: [TreeReplacement] = []) throws -> TreeIndexState {
        guard let old = try treeState() else { throw DirectoryIndexError.unavailable }
        let generation = old.generation.uuidString
        let db = try requireDatabase()
        try Self.execute("BEGIN IMMEDIATE", operation: "actualisation de l’arborescence", database: db)
        do {
            try validateWriter(staged)
            var affected = Set<String>()
            // A removed direct child can be an entire old directory. Prune its
            // descendants too; a shallow parent refresh must not leave ghosts.
            for replacement in replacements where !replacement.recursive {
                let oldChildren = try children(of: replacement.directory.path).filter { $0.path != replacement.directory.path }
                let freshChildren = try treeItems(generation: staged.uuidString, predicate: "parent_path = ? AND +is_directory = 1", arguments: [Self.pathKey(replacement.directory.path)])
                let names = Set(freshChildren.map { $0.url.path })
                for removed in oldChildren where !names.contains(removed.path) {
                    try deleteTreeSubtree(removed.path, generation: generation)
                    try removeSubtree(at: removed.path)
                }
            }
            for replacement in replacements {
                let path = Self.pathKey(replacement.directory.standardized.path)
                try validatePath(path)
                let predicate = replacement.recursive ? Self.subtreePredicate : "(parent_path = ? AND path <> ?)"
                let stmt = try Self.prepare("DELETE FROM tree_items WHERE generation = ? AND \(predicate)", operation: "remplacement des métadonnées", database: db)
                defer { sqlite3_finalize(stmt) }
                let args = [generation] + (replacement.recursive ? Self.subtreeArguments(path) : [path, path])
                for (i, value) in args.enumerated() { try Self.bindText(value, at: Int32(i + 1), to: stmt, database: db) }
                try Self.stepDone(stmt, operation: "remplacement des métadonnées", database: db)
                if replacement.recursive { try removeSubtree(at: path) }
                var ancestor = URL(fileURLWithPath: path)
                while true {
                    affected.insert(ancestor.path)
                    if ancestor.path == root.path { break }
                    ancestor.deleteLastPathComponent()
                }
            }
            let dirs = try treeItems(generation: staged.uuidString, predicate: "is_directory = 1")
            affected.formUnion(dirs.map { $0.url.path })
            let merge = try Self.prepare("INSERT OR REPLACE INTO tree_items SELECT ?, path, parent_path, is_directory, logical_size, allocated_size, category, cleanup_candidate, metadata FROM tree_items WHERE generation = ?", operation: "fusion des changements", database: db)
            defer { sqlite3_finalize(merge) }
            try Self.bindText(generation, at: 1, to: merge, database: db); try Self.bindText(staged.uuidString, at: 2, to: merge, database: db)
            try Self.stepDone(merge, operation: "fusion des changements", database: db)
            try rebuildAffectedDirectories(affected, generation: generation)
            var completed = DirtyFolders()
            completed.insert(replacements)
            let unresolvedCandidates = old.snapshot.issues.filter { issue in
                if !contains(issue.path) || completed.covers(issue.path, recursive: false) { return false }
                let url = URL(fileURLWithPath: issue.path)
                return !completed.contains(url.deletingLastPathComponent().path) || ScanPathPolicy.identity(url)?.fileType == UInt16(S_IFDIR)
            } + issues
            var seenIssues = Set<[String]>()
            let unresolved = unresolvedCandidates.filter { seenIssues.insert([$0.path, $0.message, String($0.isPermissionError)]).inserted }
            let snapshot = replacements.isEmpty && issues.isEmpty ? old.snapshot : try makeTreeSnapshot(old: old.snapshot, generation: generation, issues: unresolved)
            let state = TreeIndexState(generation: old.generation, checkpoint: checkpoint, snapshot: snapshot, synchronizedAt: Date(), pending: pending)
            try saveTreeState(state)
            try Task.checkCancellation()
            try Self.execute("COMMIT", operation: "validation des changements", database: db)
            return state
        } catch { try? Self.execute("ROLLBACK", operation: "annulation des changements", database: db); throw error }
    }

    private func deleteTreeSubtree(_ path: String, generation: String) throws {
        let db = try requireDatabase()
        let stmt = try Self.prepare("DELETE FROM tree_items WHERE generation = ? AND \(Self.subtreePredicate)", operation: "retrait des descendants disparus", database: db)
        defer { sqlite3_finalize(stmt) }
        for (i, value) in ([generation] + Self.subtreeArguments(path)).enumerated() { try Self.bindText(value, at: Int32(i + 1), to: stmt, database: db) }
        try Self.stepDone(stmt, operation: "retrait des descendants disparus", database: db)
    }

    private func rebuildAffectedDirectories(_ paths: Set<String>, generation: String) throws {
        let db = try requireDatabase()
        for path in paths.sorted(by: { $0.utf8.count > $1.utf8.count }) {
            try Task.checkCancellation()
            let item = try treeItems(generation: generation, predicate: "path = ? AND is_directory = 1", arguments: [Self.pathKey(path)]).first
            if item == nil && path != root.path { continue }
            let base = item ?? FileSystemItem(url: root, logicalSize: 0, allocatedSize: 0, isDirectory: true)
            let count = try Self.prepare("SELECT COALESCE(SUM(logical_size),0), COALESCE(SUM(allocated_size),0), COUNT(*) FROM tree_items WHERE generation = ? AND parent_path = ? AND +is_directory = 0", operation: "total des fichiers modifiés", database: db)
            defer { sqlite3_finalize(count) }
            try Self.bindText(generation, at: 1, to: count, database: db); try Self.bindPath(path, at: 2, to: count, database: db)
            guard sqlite3_step(count) == SQLITE_ROW else { throw DirectoryIndexError.unavailable }
            let children = try children(of: path).filter { $0.path != path }
            let summary = DirectorySummary(item: FileSystemItem(url: base.url, logicalSize: children.reduce(sqlite3_column_int64(count, 0)) { SaturatingArithmetic.addNonnegative($0, $1.logicalSize) }, allocatedSize: children.reduce(sqlite3_column_int64(count, 1)) { SaturatingArithmetic.addNonnegative($0, $1.allocatedSize) }, isDirectory: true, isPackage: base.isPackage, isHidden: base.isHidden, creationDate: base.creationDate, modificationDate: base.modificationDate, category: base.category, safety: base.safety), volumeID: volumeID, directFileCount: Int(sqlite3_column_int64(count, 2)), directDirectoryCount: children.count)
            let insert = try Self.prepare("INSERT OR REPLACE INTO directories VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", operation: "actualisation des parents", database: db)
            defer { sqlite3_finalize(insert) }
            try Self.bind(summary, to: insert, database: db); try Self.stepDone(insert, operation: "actualisation des parents", database: db)
        }
    }

    private func makeTreeSnapshot(old: ScanSnapshot, generation: String, issues: [ScanIssue]) throws -> ScanSnapshot {
        let db = try requireDatabase()
        // Answered by tree_category_totals alone: no file of the disk is looked up separately.
        let sums = try Self.prepare("SELECT category, COALESCE(SUM(logical_size),0), COALESCE(SUM(allocated_size),0), COUNT(*) FROM tree_items WHERE generation = ? AND is_directory = 0 GROUP BY category", operation: "actualisation des catégories", database: db)
        defer { sqlite3_finalize(sums) }
        try Self.bindText(generation, at: 1, to: sums, database: db)
        var totalsByCategory: [String: (logical: Int64, allocated: Int64, files: Int)] = [:]
        while true {
            let code = sqlite3_step(sums)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { throw DirectoryIndexError.unavailable }
            totalsByCategory[String(cString: sqlite3_column_text(sums, 0))] = (sqlite3_column_int64(sums, 1), sqlite3_column_int64(sums, 2), Int(sqlite3_column_int64(sums, 3)))
        }
        let categories = try ItemCategory.allCases.map { category in
            let total = totalsByCategory[category.rawValue] ?? (0, 0, 0)
            return CategorySummary(category: category, logicalBytes: total.logical, allocatedBytes: total.allocated, fileCount: total.files, topContributors: total.files == 0 ? [] : try treeItems(generation: generation, predicate: "is_directory = 0 AND category = ?", arguments: [category.rawValue], suffix: "ORDER BY allocated_size DESC, path LIMIT 500"))
        }
        let report = CategoryReport(summaries: categories, permissionErrors: issues.filter(\.isPermissionError).count, isComplete: true)
        let directories = try Self.prepare("SELECT \(Self.summaryColumns) FROM directories ORDER BY allocated_size DESC, path LIMIT 2000", operation: "actualisation des dossiers principaux", database: db)
        defer { sqlite3_finalize(directories) }
        var tops: [FileSystemItem] = []
        while true {
            let code = sqlite3_step(directories)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { throw DirectoryIndexError.unavailable }
            tops.append(Self.decodeSummary(directories, volumeID: volumeID).fileSystemItem)
        }
        var cleanup = CleanupAnalyzer()
        for item in try treeItems(generation: generation, predicate: "+is_directory = 0 AND cleanup_candidate = 1") { cleanup.observeFile(item) }
        // Only the folders a cleanup rule can keep are decoded, not every folder of the disk.
        let trash = Self.pathKey(cleanup.trashPath)
        let candidates = try treeItems(generation: generation, predicate: "+is_directory = 1 AND path IN (SELECT path FROM directories WHERE allocated_size >= \(CleanupAnalyzer.minimumDirectoryBytes) OR path = ?)", arguments: [trash])
        let totals = try summaries(forPaths: candidates.map { $0.url.path })
        let counted = try Self.prepare("SELECT COUNT(*) FROM tree_items WHERE generation = ?1 AND is_directory = 1 UNION ALL SELECT COUNT(*) FROM tree_items WHERE generation = ?1 AND path = ?2 AND is_directory = 1", operation: "nombre de dossiers", database: db)
        defer { sqlite3_finalize(counted) }
        try Self.bindText(generation, at: 1, to: counted, database: db); try Self.bindPath(root.path, at: 2, to: counted, database: db)
        guard sqlite3_step(counted) == SQLITE_ROW else { throw DirectoryIndexError.unavailable }
        var directoryCount = Int(sqlite3_column_int64(counted, 0))
        guard sqlite3_step(counted) == SQLITE_ROW else { throw DirectoryIndexError.unavailable }
        directoryCount -= Int(sqlite3_column_int64(counted, 0)) // The root itself is not counted.
        let directoryItems = candidates.compactMap { item -> FileSystemItem? in
            guard let total = totals[item.url.path] else { return nil }
            var item = item; item.logicalSize = total.logicalSize; item.allocatedSize = total.allocatedSize; item.sizeIsKnown = true
            return item
        }
        let progress = ScanProgress(filesScanned: categories.reduce(0) { $0 + $1.fileCount }, directoriesScanned: directoryCount, allocatedBytesDiscovered: report.identifiedAllocatedBytes, logicalBytesDiscovered: report.identifiedLogicalBytes, currentPath: root.path, permissionErrors: report.permissionErrors, skippedItems: old.progress.skippedItems, startedAt: old.progress.startedAt)
        return ScanSnapshot(root: root, progress: progress, topFiles: try treeItems(generation: generation, predicate: "is_directory = 0", suffix: "ORDER BY allocated_size DESC, path LIMIT 2000"), topDirectories: tops, directoryContents: [:], issues: Array(issues.prefix(500)), cleanupReport: cleanup.makeReport(directories: directoryItems, permissionErrors: report.permissionErrors, isComplete: true), completedAt: old.completedAt, scanID: old.scanID, volumeID: volumeID, indexVersion: Self.schemaVersion, categoryReport: report)
    }
}
