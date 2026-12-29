import Foundation
@testable import StorageCore

/// Keeps a test run away from the history and the indexes of the person running it.
struct TemporarySupportFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("StorageScope-Tests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        SupportFolder.current = url
    }

    func remove() { try? FileManager.default.removeItem(at: url) }
}

func testSupportFolder(_ folder: TemporarySupportFolder) throws {
    // Where the application writes: moving it would lose the history and the indexes already saved.
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    try expect(SupportFolder.standard.path == home + "/Library/Application Support/StorageScope", "L’application doit garder son dossier : \(SupportFolder.standard.path)")

    // Where the tests write.
    let database = try DirectoryIndexStore.defaultDatabaseURL(for: "essai")
    try expect(database.deletingLastPathComponent().path == folder.url.path + "/DirectoryIndexes", "Les index des tests doivent rester dans leur dossier temporaire : \(database.path)")
    let marker = "essai-" + UUID().uuidString
    try OperationJournal.append(operation: "essai", path: marker, status: "préparé")
    let history = try String(contentsOf: folder.url.appendingPathComponent("History/operations.jsonl"), encoding: .utf8)
    try expect(history.contains(marker), "L’historique des tests doit rester dans leur dossier temporaire")
}
