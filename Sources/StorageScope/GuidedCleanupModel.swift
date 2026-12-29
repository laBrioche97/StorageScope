import AppKit
import StorageCore
import SwiftUI

/// Guided cleanup: explained findings, one confirmation, then the measured result.
@MainActor
final class GuidedCleanupModel: ObservableObject {
    @Published private(set) var report: GuidedCleanupReport?
    @Published private(set) var progress: GuidedCleanupProgress?
    @Published private(set) var message = ""
    @Published var selectedIDs: Set<String> = []
    @Published var plan: GuidedRemovalPlan?
    @Published private(set) var isPlanning = false
    @Published private(set) var isRemoving = false
    @Published private(set) var results: [GuidedRemovalResult] = []
    /// Free space when this cleaning session moved its first item.
    @Published private(set) var availableBefore: Int64?

    private weak var app: AppModel?
    private let remover = GuidedItemRemover()
    private var analysis: Task<Void, Never>?
    private var generation = UUID()

    func attach(_ app: AppModel) { self.app = app }
    var isBusy: Bool { progress != nil || isPlanning || isRemoving }

    /// Old results never survive another scan or another disk.
    func reset() {
        analysis?.cancel(); analysis = nil; generation = UUID()
        report = nil; progress = nil; message = ""; selectedIDs.removeAll(); plan = nil
        if !isRemoving { results = []; availableBefore = nil }
        app?.guidedIsWorking = isBusy
    }

    func analyzeIfNeeded() {
        if report == nil, message.isEmpty { analyze() }
    }

    func analyze() {
        guard let app, !app.isPreviewMode, !isBusy, !app.operationsAreBusy,
              let volume = app.selectedVolume, app.snapshot?.completedAt != nil else { return }
        let current = UUID(); generation = current
        message = ""; selectedIDs.removeAll()
        progress = GuidedCleanupProgress(step: "Ouverture de l’analyse enregistrée…", fraction: 0)
        app.guidedIsWorking = true
        let installed = Set(["com.docker.docker", "com.apple.dt.Xcode"].filter { Self.isInstalled($0) })
        let environment = GuidedCleanupEnvironment(home: DeletionSafetyPolicy.currentHomeURL, systemRoot: URL(fileURLWithPath: "/"),
            isApplicationInstalled: { installed.contains($0) }, openFiles: { OpenFileInspector.snapshot() })
        analysis = Task { [weak self] in
            var finished: GuidedCleanupReport?, failure: String?
            do {
                let store = try await Task.detached(priority: .userInitiated) { try DirectoryIndexStore(volumeID: volume.id, root: volume.url) }.value
                for await event in GuidedCleanupAnalyzer(environment: environment).analyze(store: store, capacity: volume.capacity, available: volume.available) {
                    guard let self, generation == current else { return }
                    switch event {
                    case .progress(let value): progress = value
                    case .completed(let value): finished = value
                    case .failed(let value): failure = value
                    }
                }
            } catch { failure = error.localizedDescription }
            guard let self, generation == current else { return }
            progress = nil; analysis = nil
            if let finished { report = finished }
            else { message = "L’analyse guidée n’a pas abouti" + (failure.map { " : \($0)" } ?? ".") }
            app.guidedIsWorking = isBusy
        }
    }

    func cancelAnalysis() {
        analysis?.cancel(); analysis = nil; generation = UUID(); progress = nil
        message = "Analyse guidée annulée."
        app?.guidedIsWorking = isBusy
    }

    var selectedFindings: [GuidedFinding] { report?.findings.filter { selectedIDs.contains($0.id) && $0.canSelect } ?? [] }

    func setSelected(_ finding: GuidedFinding, _ selected: Bool) {
        guard finding.canSelect, !isBusy else { return }
        if selected { selectedIDs.insert(finding.id) } else { selectedIDs.remove(finding.id) }
    }

    /// Captures what is about to be reviewed; nothing moves before `confirm`.
    func review(adding recognized: [GuidedFinding]) {
        guard let app, !isBusy, !app.operationsAreBusy else { return }
        let findings = selectedFindings + recognized
        guard !findings.isEmpty else { return }
        isPlanning = true; app.guidedIsWorking = true
        Task {
            plan = await remover.plan(findings)
            isPlanning = false; app.guidedIsWorking = isBusy
        }
    }

    func confirm(_ reviewed: GuidedRemovalPlan) {
        guard let app, !isBusy, !reviewed.ready.isEmpty else { return }
        plan = nil; isRemoving = true; app.guidedIsWorking = true
        if availableBefore == nil { availableBefore = app.selectedVolume?.available }
        Task {
            let outcome = await remover.execute(reviewed)
            results = outcome
            let moved = outcome.filter { $0.status == .trashed }.map(\.finding)
            let identifiers = Set(moved.map(\.id))
            report = report?.removing(identifiers)
            selectedIDs.subtract(identifiers)
            await app.registerGuidedRemoval(moved)
            isRemoving = false; app.guidedIsWorking = isBusy
        }
    }

    func dismissResults() { results = [] }

    /// Launch Services keeps answering for an application that sits in the Trash.
    private static func isInstalled(_ identifier: String) -> Bool {
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: identifier).contains { !$0.path.contains("/.Trash") }
    }

    /// Demonstration content for the offscreen interface validation only.
    func present(_ report: GuidedCleanupReport, results: [GuidedRemovalResult] = [], availableBefore: Int64? = nil) {
        self.report = report; self.results = results; self.availableBefore = availableBefore
    }
}

extension AppModel {
    /// Allowlist items join the same review as the guided findings.
    var recognizedSelection: [GuidedFinding] {
        let selected = Set(selectedCleanupItems.map(\.id))
        return (displayedCleanupReport?.suggestions ?? []).flatMap { suggestion in
            suggestion.items.filter { selected.contains($0.id) && suggestion.action == .reviewAndTrash && $0.isTrashable }.map { item in
                var size = ReclaimableSize()
                size.allocatedBytes = item.allocatedSize; size.reclaimableBytes = item.allocatedSize; size.latestModification = item.modificationDate
                return GuidedFinding(kind: .recognizedItem, url: item.url, isDirectory: item.isDirectory, title: item.name, summary: suggestion.title,
                    consequence: suggestion.explanation, recovery: "", checks: [], size: size, removal: .trash)
            }
        }
    }

    /// The prudent rules, without what the guided findings already explain better.
    var remainingSuggestions: [CleanupSuggestion] {
        guard let report = displayedCleanupReport else { return [] }
        return report.removing(paths: guided.report?.findings.map(\.url.path) ?? []).suggestions
    }
}
