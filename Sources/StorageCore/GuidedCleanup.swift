import Foundation

public enum GuidedFindingKind: String, Codable, CaseIterable, Sendable {
    case projectOutput, projectCopies, installers, manualTools, packageArchives, dockerDisk, simulators, temporaryWork
    /// Items from the prudent allowlist, reviewed through the same confirmation.
    case recognizedItem

    public var title: String {
        switch self {
        case .projectOutput: "Résultats de compilation de vos projets"
        case .projectCopies: "Plusieurs copies d’un même projet"
        case .installers: "Installateurs téléchargés"
        case .manualTools: "Outils installés à la main"
        case .packageArchives: "Paquets Python déjà installés"
        case .dockerDisk: "Disque de Docker"
        case .simulators: "Simulateurs d’iPhone et d’iPad"
        case .temporaryWork: "Gros dossiers temporaires"
        case .recognizedItem: "Caches et fichiers reconnus"
        }
    }

    public var explanation: String {
        switch self {
        case .projectOutput: "Fabriqués par vos outils à partir du code. Ils se refabriquent en relançant la compilation."
        case .projectCopies: "Le même projet, présent dans plusieurs dossiers. Une copie n’est proposée que si tout son travail a été envoyé en ligne."
        case .installers: "Une fois l’application installée, le fichier d’installation ne sert plus."
        case .manualTools: "Compilateurs et archives rangés hors des Applications, souvent oubliés après un cours ou un essai."
        case .packageArchives: "Archives gardées par Anaconda après installation."
        case .dockerDisk: "Un seul fichier qui contient tout ce que vous avez fait dans Docker."
        case .simulators: "Systèmes iOS téléchargés pour tester des applications avec Xcode."
        case .temporaryWork: "Laissés par un programme dans le dossier temporaire de macOS."
        case .recognizedItem: "Éléments repérés par les règles prudentes de StorageScope."
        }
    }
}

public struct GuidedCheck: Hashable, Sendable {
    public enum Level: Int, Hashable, Sendable { case reassuring, attention, blocking }
    public let level: Level
    public let text: String
    public init(_ level: Level, _ text: String) { self.level = level; self.text = text }
}

public enum GuidedRemoval: Hashable, Sendable {
    /// Ordinary move to the Trash, reversible until it is emptied.
    case trash
    /// The item belongs to an administrator: Finder moves it and macOS itself asks for the password.
    case finder
    /// Apple's own tool must do it. StorageScope only shows the commands.
    case commands([String])
    case inspectOnly
}

public struct GuidedFinding: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public let kind: GuidedFindingKind
    public let url: URL
    public let isDirectory: Bool
    public let title: String
    /// What it is, what is lost by removing it, and how to get it back.
    public let summary: String
    public let consequence: String
    public let recovery: String
    public let checks: [GuidedCheck]
    public let size: ReclaimableSize
    public let removal: GuidedRemoval

    public init(kind: GuidedFindingKind, url: URL, isDirectory: Bool, title: String, summary: String, consequence: String,
                recovery: String, checks: [GuidedCheck], size: ReclaimableSize, removal: GuidedRemoval) {
        self.kind = kind; self.url = url; self.isDirectory = isDirectory; self.title = title; self.summary = summary
        self.consequence = consequence; self.recovery = recovery; self.checks = checks; self.size = size; self.removal = removal
    }

    public var isBlocked: Bool { checks.contains { $0.level == .blocking } }
    public var canSelect: Bool { !isBlocked && (removal == .trash || removal == .finder) }
    /// The item handed to the trash service, carrying only what was measured here.
    public var item: FileSystemItem {
        FileSystemItem(url: url, logicalSize: size.allocatedBytes, allocatedSize: size.reclaimableBytes, isDirectory: isDirectory,
            modificationDate: size.latestModification, category: .development,
            safety: DeletionSafetyPolicy.safety(for: url, isDirectory: isDirectory))
    }
}

public struct GuidedCleanupReport: Sendable {
    public let map: StorageMap
    public let findings: [GuidedFinding]
    public let generatedAt: Date
    public var selectableBytes: Int64 { Self.bytes(of: findings.filter(\.canSelect)) }

    /// A result inside a selected project is already part of that project.
    public static func withoutNested(_ findings: [GuidedFinding]) -> [GuidedFinding] {
        var kept: [GuidedFinding] = []
        for finding in findings.sorted(by: { $0.url.path.count < $1.url.path.count })
        where !kept.contains(where: { finding.url.path.hasPrefix($0.url.path + "/") }) { kept.append(finding) }
        return kept
    }

    public static func bytes(of findings: [GuidedFinding]) -> Int64 {
        withoutNested(findings).reduce(0) { SaturatingArithmetic.addNonnegative($0, $1.size.reclaimableBytes) }
    }

    public init(map: StorageMap, findings: [GuidedFinding], generatedAt: Date) {
        self.map = map; self.findings = findings; self.generatedAt = generatedAt
    }
    /// Same report once some findings have left their place.
    public func removing(_ identifiers: Set<String>) -> Self {
        Self(map: map, findings: findings.filter { !identifiers.contains($0.id) }, generatedAt: generatedAt)
    }
}

public struct GuidedCleanupProgress: Sendable {
    public let step: String
    public let fraction: Double
    public init(step: String, fraction: Double) { self.step = step; self.fraction = fraction }
}

public enum GuidedCleanupEvent: Sendable {
    case progress(GuidedCleanupProgress)
    case completed(GuidedCleanupReport)
    case failed(String)
}

/// Everything the analysis asks the Mac, replaceable by disposable folders in tests.
public struct GuidedCleanupEnvironment: Sendable {
    public var home: URL
    public var systemRoot: URL
    public var now: Date
    public var minimumBytes: Int64
    public var isApplicationInstalled: @Sendable (_ bundleIdentifier: String) -> Bool
    public var openFiles: @Sendable () -> OpenFileSnapshot

    public init(home: URL, systemRoot: URL, now: Date = Date(), minimumBytes: Int64 = 200 * 1_048_576,
                isApplicationInstalled: @escaping @Sendable (String) -> Bool, openFiles: @escaping @Sendable () -> OpenFileSnapshot) {
        self.home = home; self.systemRoot = systemRoot; self.now = now; self.minimumBytes = minimumBytes
        self.isApplicationInstalled = isApplicationInstalled; self.openFiles = openFiles
    }

    func system(_ path: String) -> URL { systemRoot.appendingPathComponent(path) }
}

extension DeletionSafetyPolicy {
    /// Folders of `/usr/local` and `/opt` that belong to macOS conventions or to a package manager.
    static let sharedToolFolders: Set<String> = [
        "bin", "etc", "games", "include", "lib", "libexec", "sbin", "share", "src", "var", "opt", "cellar", "caskroom",
        "frameworks", "homebrew", "local", "x11", "cisco", "man", "remotedesktop"
    ]
    static let archiveExtensions: Set<String> = ["gz", "tgz", "xz", "bz2", "zip", "tar", "dmg", "pkg", "iso", "xip"]

    /// Exact places opened to the guided cleanup only, on top of the ordinary user
    /// selection. Each one is a direct child of a known folder, never the folder itself.
    public static func allowsGuidedRemoval(_ url: URL, kind: GuidedFindingKind, isDirectory: Bool,
                                           home: URL = currentHomeURL, systemRoot: URL = URL(fileURLWithPath: "/")) -> Bool {
        let path = url.standardized.path
        let parent = url.standardized.deletingLastPathComponent().path
        guard path == url.path, !isCloudPath(path), !isManagedGamePath(path) else { return false }
        func system(_ value: String) -> String { systemRoot.appendingPathComponent(value).path }
        switch kind {
        case .temporaryWork:
            return isDirectory && parent == system("private/tmp") && !url.lastPathComponent.hasPrefix(".")
        case .dockerDisk:
            return !isDirectory && path == home.path + "/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw"
        case .manualTools:
            guard [system("opt"), system("usr/local")].contains(parent) else { return false }
            return isDirectory ? !sharedToolFolders.contains(url.lastPathComponent.lowercased())
                : archiveExtensions.contains(url.pathExtension.lowercased())
        case .simulators:
            return false
        case .packageArchives:
            let environment = url.deletingLastPathComponent()
            return isDirectory && url.lastPathComponent == "pkgs"
                && FileManager.default.fileExists(atPath: environment.appendingPathComponent("conda-meta").path)
                && !isProtectedForUserSelection(url, isDirectory: true, homeURL: home)
        case .projectOutput, .projectCopies, .installers, .recognizedItem:
            // Personal findings never leave the account, even where the Explorer could go.
            return path.hasPrefix(home.path + "/") && !isProtectedForUserSelection(url, isDirectory: isDirectory, homeURL: home)
        }
    }

    /// Finder may ask for an administrator password: only tools installed outside
    /// the account ever justify it.
    static func allowsAdministratorRemoval(_ url: URL, kind: GuidedFindingKind, isDirectory: Bool) -> Bool {
        [.manualTools, .packageArchives].contains(kind) && url.standardized.path.hasPrefix(kind == .manualTools ? "/" : "/opt/")
            && allowsGuidedRemoval(url, kind: kind, isDirectory: isDirectory)
    }
}
