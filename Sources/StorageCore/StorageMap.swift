import Foundation

public enum StorageMapGroup: String, CaseIterable, Sendable {
    case system, applications, applicationData, tools, projects, personal, temporary, caches, trash, shared, other, unmeasured

    public var title: String {
        switch self {
        case .system: "macOS"
        case .applications: "Applications"
        case .applicationData: "Données des applications"
        case .tools: "Outils de programmation"
        case .projects: "Projets de programmation"
        case .personal: "Vos fichiers"
        case .temporary: "Travail temporaire"
        case .caches: "Caches et journaux"
        case .trash: "Corbeille"
        case .shared: "Autres comptes et dossier partagé"
        case .other: "Autres dossiers"
        case .unmeasured: "Non visible pour StorageScope"
        }
    }

    public var explanation: String {
        switch self {
        case .system: "Le système, ses mises à jour et ses fichiers de travail. À laisser à macOS."
        case .applications: "Les programmes installés. Ils se désinstallent dans « Applications et jeux »."
        case .applicationData: "Ce que vos applications enregistrent : réglages, bibliothèques, machines virtuelles."
        case .tools: "Compilateurs, simulateurs, Python, Node, Docker… Souvent installés pour un seul projet."
        case .projects: "Les dossiers suivis par Git, avec ce que leur compilation a produit."
        case .personal: "Bureau, Documents, Téléchargements, images, musique, vidéos et vos autres dossiers, hors projets."
        case .temporary: "Dossiers créés par un programme ou un assistant le temps d’un travail, parfois oubliés."
        case .caches: "Copies temporaires, recréées quand une application en a besoin."
        case .trash: "Déjà supprimé, mais l’espace n’est rendu qu’une fois la Corbeille vidée."
        case .shared: "Dossiers d’autres personnes et fichiers partagés sur ce Mac."
        case .other: "Tout le reste, sans emplacement reconnu."
        case .unmeasured: "macOS protège Photos, Mail ou Messages, et garde des fichiers de démarrage, des mises à jour et des instantanés qui ne se lisent pas."
        }
    }
}

public struct StorageMapPart: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let bytes: Int64
    /// Plain-language warning for a folder that must not be removed by hand.
    public let note: String?
    public init(url: URL, bytes: Int64, note: String? = nil) { self.url = url; self.bytes = bytes; self.note = note }
}

public struct StorageMapEntry: Identifiable, Sendable {
    public var id: StorageMapGroup { group }
    public let group: StorageMapGroup
    public let bytes: Int64
    /// Largest folders of the group, without the parts already counted elsewhere.
    public let parts: [StorageMapPart]
    public init(group: StorageMapGroup, bytes: Int64, parts: [StorageMapPart]) { self.group = group; self.bytes = bytes; self.parts = parts }
}

public struct StorageMap: Sendable {
    public let capacity: Int64
    public let available: Int64
    public let entries: [StorageMapEntry]
    public var used: Int64 { max(0, capacity - available) }

    public init(capacity: Int64, available: Int64, entries: [StorageMapEntry]) {
        self.capacity = capacity; self.available = available; self.entries = entries
    }
}

/// Every folder belongs to its closest classified ancestor, so nothing is counted twice.
enum StorageMapBuilder {
    static let toolFolderNames: Set<String> = [
        ".cargo", ".rustup", ".npm", ".nvm", ".pnpm-store", ".yarn", ".bun", ".deno", ".gradle", ".m2", ".android", ".conda",
        ".pyenv", ".rbenv", ".gem", ".cocoapods", ".swiftpm", ".docker", ".vscode", ".cursor", ".cache", ".local", ".opam",
        ".ghcup", ".cabal", ".stack", ".julia", ".dotnet", ".nuget", ".pub-cache", ".expo", ".ollama", ".vagrant.d", ".codex", ".claude",
        ".p2", ".codeium", ".sqldeveloper", ".duckdb",
        "go", "opt", "anaconda3", "miniconda3", "miniforge3", "mambaforge"
    ]
    private static let personalFolderNames = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public"]

    static func build(store: DirectoryIndexStore, home: URL, systemRoot: URL, projects: [URL], capacity: Int64, available: Int64) async throws -> StorageMap {
        let isStartup = store.root.path == systemRoot.path
        func system(_ path: String) -> String { systemRoot.path == "/" ? "/" + path : systemRoot.path + "/" + path }
        var groups: [String: StorageMapGroup] = [store.root.path: .other]

        if isStartup {
            for name in ["System", "usr", "bin", "sbin", "private", "Library", "cores"] { groups[system(name)] = .system }
            for name in ["opt", "usr/local", "Library/Developer", "Library/Java"] { groups[system(name)] = .tools }
            for name in ["Library/Caches", "Library/Logs", "private/var/folders", "private/var/log"] { groups[system(name)] = .caches }
            groups[system("private/tmp")] = .temporary
            groups[system("Applications")] = .applications
            groups[system("Library/Application Support")] = .applicationData
            groups[system("Users")] = .shared
            let library = home.path + "/Library"
            groups[home.path] = .personal
            groups[home.path + "/Applications"] = .applications
            groups[home.path + "/.Trash"] = .trash
            groups[library] = .applicationData
            for name in ["Caches", "Logs"] { groups[library + "/" + name] = .caches }
            for name in ["Developer", "Android", "Containers/com.docker.docker"] { groups[library + "/" + name] = .tools }
            for name in personalFolderNames { groups[home.path + "/" + name] = .personal }
            for name in toolFolderNames { groups[home.path + "/" + name] = .tools }
            for project in projects { groups[project.path] = .projects }
            // Name the largest members of the wide containers instead of one opaque total.
            for (container, group) in [(library + "/Application Support", StorageMapGroup.applicationData), (library + "/Containers", .applicationData),
                                       (library + "/Group Containers", .applicationData), (system("Applications"), .applications),
                                       (system("opt"), .tools), (system("usr/local"), .tools), (system("private"), .system), (system("private/tmp"), .temporary),
                                       (home.path + "/Library/Developer", .tools), (system("Library/Developer"), .tools)] {
                guard isInside(container, store.root.path) else { continue }
                for child in try await store.children(of: container, limit: 12) where groups[child.path] == nil { groups[child.path] = group }
            }
            // A hidden folder of the account is written by an application, not by its owner.
            for child in try await store.children(of: home.path, limit: 40) where groups[child.path] == nil {
                groups[child.path] = (child.path as NSString).lastPathComponent.hasPrefix(".") ? .applicationData : .personal
            }
        } else {
            for child in try await store.children(of: store.root.path, limit: 20) { groups[child.path] = .other }
            for project in projects { groups[project.path] = .projects }
        }

        let sizes = try await store.summaries(forPaths: groups.keys.filter { isInside($0, store.root.path) }).mapValues(\.allocatedSize)
        var own = sizes
        for path in sizes.keys where path != store.root.path {
            var parent = (path as NSString).deletingLastPathComponent
            while sizes[parent] == nil, parent != "/", parent.count > store.root.path.count { parent = (parent as NSString).deletingLastPathComponent }
            if own[parent] != nil { own[parent]! -= sizes[path] ?? 0 }
        }

        var entries: [StorageMapEntry] = []
        for group in StorageMapGroup.allCases where group != .unmeasured {
            let members = own.filter { groups[$0.key] == group && $0.value > 0 }
            let bytes = members.values.reduce(Int64(0)) { SaturatingArithmetic.addNonnegative($0, $1) }
            guard bytes > 0 else { continue }
            let parts = members.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(8)
                .map { StorageMapPart(url: URL(fileURLWithPath: $0.key, isDirectory: true), bytes: $0.value, note: note(for: $0.key, home: home.path)) }
            entries.append(StorageMapEntry(group: group, bytes: bytes, parts: parts))
        }
        entries.sort { $0.bytes > $1.bytes }
        let measured = sizes[store.root.path] ?? 0
        let hidden = capacity - available - measured
        if capacity > 0, hidden > 0 { entries.append(StorageMapEntry(group: .unmeasured, bytes: hidden, parts: [])) }
        return StorageMap(capacity: capacity, available: available, entries: entries)
    }

    private static func isInside(_ path: String, _ root: String) -> Bool { root == "/" || path == root || path.hasPrefix(root + "/") }

    private static func note(for path: String, home: String) -> String? {
        switch path {
        case home + "/Library/Application Support/Claude":
            "Contient la machine virtuelle de l’application Claude : à gérer depuis l’application."
        case home + "/Library/Containers/com.docker.docker": "Contient le disque de Docker."
        case home + "/Library/Application Support/MobileSync": "Contient vos sauvegardes d’iPhone et d’iPad."
        case home: "Dossiers et fichiers rangés directement dans votre dossier personnel."
        default: nil
        }
    }
}
