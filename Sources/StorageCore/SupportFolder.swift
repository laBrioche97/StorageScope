import Foundation

/// Folder where StorageScope keeps its own history and indexes.
enum SupportFolder {
    static let standard = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/StorageScope", isDirectory: true)

    /// The application never changes it. The test program replaces it once, before
    /// any other work starts, which is why it needs no lock.
    nonisolated(unsafe) static var current = standard
}
