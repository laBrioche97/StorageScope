import Darwin
import Foundation

public enum GuidedRemovalStatus: Sendable { case trashed, blocked, cancelled, denied, notConfirmed, failed }

public struct GuidedRemovalResult: Identifiable, Sendable {
    public var id: String { finding.id }
    public let finding: GuidedFinding
    public let status: GuidedRemovalStatus
    public let message: String?
    /// Where the item now is, when macOS reported it.
    public let resultingURL: URL?
    public init(finding: GuidedFinding, status: GuidedRemovalStatus, message: String? = nil, resultingURL: URL? = nil) {
        self.finding = finding; self.status = status; self.message = message; self.resultingURL = resultingURL
    }
}

/// What the person reviewed: the identity captured before the confirmation is the
/// only one that may be moved afterwards.
public struct GuidedRemovalPlan: Sendable {
    public struct Step: Identifiable, Sendable {
        public var id: String { finding.id }
        public let finding: GuidedFinding
        public let preflight: TrashPreflightResult?
        public let identity: FileIdentity?
        public let error: String?
    }
    public let steps: [Step]
    public var ready: [Step] { steps.filter { $0.error == nil } }
    public var bytes: Int64 { ready.reduce(0) { SaturatingArithmetic.addNonnegative($0, $1.finding.size.reclaimableBytes) } }
}

public actor GuidedItemRemover {
    private let trash: TrashService
    private let openFiles: @Sendable () -> OpenFileSnapshot

    public init(trash: TrashService = TrashService(), openFiles: @escaping @Sendable () -> OpenFileSnapshot = { OpenFileInspector.snapshot() }) {
        self.trash = trash; self.openFiles = openFiles
    }

    public func plan(_ findings: [GuidedFinding]) async -> GuidedRemovalPlan {
        var steps: [GuidedRemovalPlan.Step] = []
        for finding in GuidedCleanupReport.withoutNested(findings.filter(\.canSelect)) {
            guard Self.identity(finding.url) != nil else {
                steps.append(.init(finding: finding, preflight: nil, identity: nil, error: "L’élément n’existe plus."))
                continue
            }
            if finding.removal == .finder {
                var failure: String?
                let identity = Self.identity(finding.url)
                do { try Self.validate(finding, identity: identity) } catch { failure = error.localizedDescription }
                steps.append(.init(finding: finding, preflight: nil, identity: identity, error: failure))
            } else {
                let result = await trash.preflight([finding.item], authorization: .guidedCleanup(finding.kind)).first
                steps.append(.init(finding: finding, preflight: result, identity: result?.identity,
                    error: result?.isReady == true ? nil : result?.errorDescription ?? "Vérification impossible."))
            }
        }
        return GuidedRemovalPlan(steps: steps)
    }

    /// Runs only after the explicit confirmation of `plan`. Items are independent:
    /// one refusal never prevents, nor widens, the others.
    public func execute(_ plan: GuidedRemovalPlan) async -> [GuidedRemovalResult] {
        let open = openFiles()
        var results: [GuidedRemovalResult] = []
        for step in plan.ready {
            let finding = step.finding
            if Task.isCancelled { results.append(.init(finding: finding, status: .cancelled)); continue }
            let programs = open.processes(using: finding.url)
            guard programs.isEmpty else {
                results.append(.init(finding: finding, status: .blocked, message: "Utilisé par \(programs.prefix(3).joined(separator: ", ")) depuis votre sélection. Rien n’a été déplacé."))
                continue
            }
            if let preflight = step.preflight {
                let result = await trash.trashWithResults([preflight]).first
                results.append(.init(finding: finding, status: result?.status == .trashed ? .trashed : .failed,
                    message: result?.errorDescription, resultingURL: result?.resultingURL))
            } else if let identity = step.identity {
                results.append(await moveWithFinder(finding, identity: identity))
            }
        }
        return results
    }

    private func moveWithFinder(_ finding: GuidedFinding, identity: FileIdentity) async -> GuidedRemovalResult {
        let url = finding.url
        do { try Self.validate(finding, identity: identity) }
        catch { return .init(finding: finding, status: .failed, message: error.localizedDescription) }
        try? OperationJournal.append(operation: "nettoyage guidé — Finder", path: url.path, status: "préparé")
        let response = await Task.detached(priority: .userInitiated) {
            FinderRecycler.recycle(url) { try Self.validate(finding, identity: identity) }
        }.value
        let result: GuidedRemovalResult
        // Only the disappearance of the reviewed item proves the move.
        if Self.identity(url) == nil {
            result = .init(finding: finding, status: .trashed, resultingURL: response.url)
        } else if Self.identity(url) != identity {
            result = .init(finding: finding, status: .notConfirmed, message: "L’élément a changé pendant l’opération. Vérifiez-le dans le Finder.")
        } else if response.code == -128 {
            result = .init(finding: finding, status: .cancelled, message: "Vous avez annulé la demande de macOS. Rien n’a été déplacé.")
        } else if response.code == -1743 {
            result = .init(finding: finding, status: .denied, message: "Autorisez StorageScope à utiliser le Finder dans Réglages, Confidentialité et sécurité, Automatisation. Rien n’a été déplacé.")
        } else if response.code == -1712 {
            result = .init(finding: finding, status: .notConfirmed, message: "Le Finder n’a pas répondu à temps. Regardez s’il attend votre mot de passe, puis recalculez.")
        } else {
            result = .init(finding: finding, status: .failed, message: response.message ?? "Le Finder n’a rien déplacé.")
        }
        try? OperationJournal.append(operation: "nettoyage guidé — Finder", path: url.path,
            status: result.status == .trashed ? "corbeille" : "non confirmé", message: result.message)
        return result
    }

    private static func validate(_ finding: GuidedFinding, identity expected: FileIdentity?) throws {
        guard finding.canSelect, finding.removal == .finder,
              DeletionSafetyPolicy.allowsAdministratorRemoval(finding.url, kind: finding.kind, isDirectory: finding.isDirectory) else {
            throw TrashError.protectedItem(finding.url.path)
        }
        var ancestor = finding.url.standardized
        while ancestor.path != "/" {
            guard try ancestor.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw TrashError.protectedItem(finding.url.path) }
            ancestor.deleteLastPathComponent()
        }
        guard let expected, identity(finding.url) == expected else { throw TrashError.identityChanged(finding.url.path) }
    }

    private static func identity(_ url: URL) -> FileIdentity? {
        var value = stat()
        guard lstat(url.path, &value) == 0 else { return nil }
        return FileIdentity(deviceID: FileIdentity.deviceID(fromRawValue: value.st_dev), inode: UInt64(value.st_ino), fileType: UInt16(value.st_mode & S_IFMT))
    }
}
