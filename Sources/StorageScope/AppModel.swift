import AppKit
import Combine
import Foundation
import QuickLookUI
import StorageCore
import SwiftUI

enum SidebarSection: String, CaseIterable, Identifiable {
    case applications = "Applications et jeux"
    case overview = "Vue d’ensemble"
    case explorer = "Explorateur"
    case largestFiles = "Plus gros fichiers"
    case largestFolders = "Plus gros dossiers"
    case categories = "Catégories"
    case cleanup = "Nettoyage conseillé"
    case volumes = "Volumes"
    case lastScan = "Dernier scan"
    var id: String { rawValue }

    var icon: String {
        switch self {
        case .overview: "chart.bar.xaxis"
        case .explorer: "folder"
        case .largestFiles: "doc.fill"
        case .largestFolders: "folder.fill"
        case .categories: "chart.pie"
        case .cleanup: "sparkles"
        case .applications: "square.grid.2x2"
        case .volumes: "internaldrive.fill"
        case .lastScan: "clock.arrow.circlepath"
        }
    }
}

enum SizeFilter: Int64, CaseIterable, Identifiable {
    case all = 0
    case mb100 = 104_857_600
    case mb500 = 524_288_000
    case gb1 = 1_073_741_824
    case gb5 = 5_368_709_120
    case gb10 = 10_737_418_240
    var id: Int64 { rawValue }
    var label: String {
        switch self { case .all: "Tout"; case .mb100: "100 Mo"; case .mb500: "500 Mo"; case .gb1: "1 Go"; case .gb5: "5 Go"; case .gb10: "10 Go" }
    }
}

enum ItemSort: String, CaseIterable, Identifiable {
    case allocated = "Taille décroissante"
    case smallest = "Taille croissante"
    case name = "Nom"
    case type = "Type"
    case date = "Date"
    case path = "Chemin"
    var id: String { rawValue }
}

enum FileKindFilter: String, CaseIterable, Identifiable {
    case all = "Fichiers et dossiers", files = "Fichiers seulement", folders = "Dossiers seulement"
    var id: String { rawValue }
}

enum ExplorerDisplayMode: String, CaseIterable, Identifiable {
    case bubbles = "Liste et bulles"
    case list = "Liste seule"
    var id: String { rawValue }
}

struct ExplorerCategoryContext: Equatable {
    let category: ItemCategory
    let totalLogicalBytes: Int64
    let totalAllocatedBytes: Int64
    let totalFileCount: Int
    let knownItemCount: Int
    let knownAllocatedBytes: Int64
    let reportIsComplete: Bool
    let generatedAt: Date
}

enum EmptyTrashStep { case inventory, confirmation, running, result }

@MainActor
final class ScanStatus: ObservableObject {
    @Published private(set) var progress = ScanProgress()
    @Published private(set) var isFinalizing = false
    private(set) var expectedItemCount: Int?

    var estimatedFraction: Double? {
        guard let expectedItemCount, expectedItemCount > 0 else { return nil }
        let current = progress.filesScanned + progress.directoriesScanned
        return min(0.99, Double(current) / Double(expectedItemCount))
    }

    func begin(expectedItemCount: Int?) {
        progress = ScanProgress()
        isFinalizing = false
        self.expectedItemCount = expectedItemCount
    }

    func update(_ progress: ScanProgress, finalizing: Bool = false) {
        self.progress = progress
        isFinalizing = finalizing
    }
}

@MainActor
final class AppModel: ObservableObject {
    let explorer = ExplorerPresentation()
    let isPreviewMode = CommandLine.arguments.contains("--verify-interface")
    @Published var trashIsWorking = false
    @Published var gameUninstallIsWorking = false
    @Published var updateIsWorking = false
    @Published var guidedIsWorking = false
    let guided = GuidedCleanupModel()
    var operationsAreBusy: Bool { updateIsWorking || localOperationsAreBusy }
    var localOperationsAreBusy: Bool {
        isScanning || cleanupIsAnalyzing || duplicateIsAnalyzing || uninstallIsWorking || trashIsWorking || gameUninstallIsWorking || guidedIsWorking || emptyTrashStep == .running
    }
    private struct SectionFilters {
        var search: String; var size: SizeFilter; var category: ItemCategory?; var order: ItemSort; var kind: FileKindFilter
    }
    private var sectionFilters: [SidebarSection: SectionFilters] = [:]
    @Published var sidebar: SidebarSection? = .applications {
        didSet {
            guard oldValue != sidebar else { return }
            if let oldValue { sectionFilters[oldValue] = SectionFilters(search: searchText, size: sizeFilter, category: categoryFilter, order: sort, kind: kindFilter) }
            let next = sidebar.flatMap { sectionFilters[$0] }
            searchText = next?.search ?? ""; sizeFilter = next?.size ?? .all; categoryFilter = next?.category
            sort = next?.order ?? .allocated; kindFilter = next?.kind ?? .all
            selectedIDs.removeAll()
        }
    }
    @Published var volumes: [StorageVolume]
    @Published var selectedVolumeID: String
    @Published var choosingExplorerStorage = false
    @Published var storageChoiceMessage = "Choisissez un stockage pour ouvrir sa racine."
    @Published var snapshot: ScanSnapshot?
    @Published var liveSummary: ScanLiveSummary?
    @Published var isScanning = false
    @Published private(set) var scanNeedsRefresh = false
    @Published private(set) var indexFreshness: IndexFreshness = .requiresScan
    @Published private(set) var indexStatusMessage = "Une analyse complète conserve toute l’arborescence accessible."
    @Published private(set) var indexSynchronizedAt: Date?
    private var synchronizationTask: Task<Void, Never>?
    private var synchronizationGeneration = UUID()

    var indexStatusHelp: String {
        let full = snapshot?.completedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Jamais"
        let sync = indexSynchronizedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Pas encore vérifiée"
        return indexStatusMessage + "\nAnalyse complète : " + full + "\nActualisation : " + sync
    }

    @discardableResult private func stopIndexSynchronization() -> Task<Void, Never>? {
        let previous = synchronizationTask
        previous?.cancel(); synchronizationTask = nil; synchronizationGeneration = UUID()
        return previous
    }

    func resumeIndexSynchronization() {
        guard !isPreviewMode, !isScanning, let volume = selectedVolume else { return }
        let previous = stopIndexSynchronization()
        let generation = synchronizationGeneration
        indexFreshness = .checking
        synchronizationTask = Task { [weak self] in
            guard let self else { return }
            await previous?.value
            guard !Task.isCancelled, generation == synchronizationGeneration, selectedVolumeID == volume.id else { return }
            for await event in PersistentScanSynchronizer.synchronize(root: volume.url, volumeID: volume.id) {
                guard !Task.isCancelled, generation == synchronizationGeneration, selectedVolumeID == volume.id, !isScanning else { return }
                switch event {
                case let .status(status, message): indexFreshness = status; indexStatusMessage = message; scanNeedsRefresh = status != .current
                case let .updated(state, settled):
                    let changed = snapshot?.categoryReport != state.snapshot.categoryReport
                    snapshot = state.snapshot; indexSynchronizedAt = state.synchronizedAt
                    let partial = !state.pending.isEmpty || !state.snapshot.issues.isEmpty || state.snapshot.progress.permissionErrors > 0
                    indexFreshness = !settled ? .checking : partial ? .partial : .current
                    indexStatusMessage = !settled ? "Reprise du journal de changements…" : partial ? "Certains emplacements restent inaccessibles. Consultez les résultats partiels." : "Les changements connus du stockage ont été intégrés."
                    scanNeedsRefresh = !settled || partial
                    if changed {
                        explorerViewCache.clear(); explorerFilterMemo = nil; validatedCleanupReport = nil
                        if sidebar == .explorer, explorerPendingDirectory == nil, let directory = currentDirectory { loadExplorerDirectory(directory) }
                    }
                }
            }
        }
    }
    @Published var searchText = ""
    @Published var sizeFilter: SizeFilter = .all
    @Published var categoryFilter: ItemCategory?
    @Published var sort: ItemSort = .allocated
    @Published var kindFilter: FileKindFilter = .all
    @Published var selectedIDs: Set<String> = []
    var currentDirectory: URL? { get { explorer.currentDirectory } set { guard explorer.currentDirectory != newValue else { return }; explorer.invalidate(); explorer.currentDirectory = newValue } }
    var explorerItems: [FileSystemItem] { get { explorer.explorerItems } set { explorer.invalidate(); explorer.explorerItems = newValue; explorerItemsRevision &+= 1; explorerFilterMemo = nil } }
    private var explorerItemsRevision: UInt64 = 0
    private var explorerPreparedRevision: UInt64 = 0
    private struct ExplorerFilterKey: Equatable {
        let revision: UInt64; let query: String; let size: SizeFilter; let category: ItemCategory?
        let order: ItemSort; let kind: FileKindFilter; let remainder: Set<String>?
    }
    private var explorerFilterMemo: (key: ExplorerFilterKey, items: [FileSystemItem])?
    var explorerIssues: [ScanIssue] { get { explorer.explorerIssues } set { explorer.invalidate(); explorer.explorerIssues = newValue } }
    var explorerIsLoading: Bool { get { explorer.explorerIsLoading } set { guard explorer.explorerIsLoading != newValue else { return }; explorer.invalidate(); explorer.explorerIsLoading = newValue } }
    var explorerLoaderVisible: Bool { get { explorer.explorerLoaderVisible } set { guard explorer.explorerLoaderVisible != newValue else { return }; explorer.invalidate(); explorer.explorerLoaderVisible = newValue } }
    var explorerPendingDirectory: URL? { get { explorer.explorerPendingDirectory } set { guard explorer.explorerPendingDirectory != newValue else { return }; explorer.invalidate(); explorer.explorerPendingDirectory = newValue } }
    var explorerVisited: Int { get { explorer.explorerVisited } set { guard explorer.explorerVisited != newValue else { return }; explorer.invalidate(); explorer.explorerVisited = newValue } }
    var navigationRevision: UUID { get { explorer.navigationRevision } set { guard explorer.navigationRevision != newValue else { return }; explorer.invalidate(); explorer.navigationRevision = newValue } }
    // Deliver an atomic row snapshot to the existing native table without
    // waiting for unrelated SwiftUI toolbar/graph layout passes.
    let explorerRowsDidChange = PassthroughSubject<[FileSystemItem], Never>()
    var navigationBack: Bool { get { explorer.navigationBack } set { guard explorer.navigationBack != newValue else { return }; explorer.invalidate(); explorer.navigationBack = newValue } }
    var navigationAnchor: UnitPoint { get { explorer.navigationAnchor } set { guard explorer.navigationAnchor != newValue else { return }; explorer.invalidate(); explorer.navigationAnchor = newValue } }
    var explorerScrollPosition: Double = .nan
    private var explorerViewCache = ExplorerSessionCache()
    private var explorerSortedSnapshot: ExplorerViewSnapshot?
    private var loaderTask: Task<Void, Never>?
    private var explorerLayoutKey: String { "\(maximumBubbles):\(Int(bubbleAvailableDiameter.isFinite ? bubbleAvailableDiameter / 16 : 0)):\(NSApp.keyWindow?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1):\(explorerDisplayMode)" }
    private func explorerCacheKey(_ directory: URL) -> String { selectedVolumeID + "|" + scanGeneration.uuidString + "|" + directory.path }
    private func saveExplorerView() {
        guard let directory = currentDirectory, explorerPendingDirectory == nil,
              var view = explorerViewCache.get(explorerCacheKey(directory)) else { return }
        view.selection = selectedIDs; view.scroll = explorerScrollPosition; view.frame = bubbleFrame; view.layout = explorerLayoutKey
        explorerViewCache.put(explorerCacheKey(directory), view)
    }
    private func publishExplorerView(_ view: ExplorerViewSnapshot, directory: URL, back: Bool, animate: Bool, recordHistory: Bool = true) {
        let previous = currentDirectory
        currentDirectory = directory; explorerItems = view.items; bubbleFrame = view.frame
        explorerSortedSnapshot = view
        explorerPreparedRevision = explorerItemsRevision
        if selectedIDs != view.selection { selectedIDs = view.selection }; explorerScrollPosition = view.scroll
        encounteredApplicationURLs.formUnion(view.items.filter { $0.isDirectory && $0.fileExtension == "app" }.map(\.url))
        if recordHistory && (explorerHistoryPosition < 0 || explorerHistory[explorerHistoryPosition] != directory) {
            explorerHistory = Array(explorerHistory.prefix(explorerHistoryPosition + 1)); explorerHistory.append(directory); explorerHistoryPosition = explorerHistory.count - 1
        }
        explorerPendingDirectory = nil; explorerLoaderVisible = false; loaderTask?.cancel()
        bubbleMessage = view.frame?.totalBytes.map { ByteCountFormatter.storage.string(fromByteCount: $0) + (view.frame?.isPartial == true ? " · analyse partielle" : " · tailles mesurées") } ?? "Tailles inconnues · analysez le disque pour compléter les bulles."
        navigationBack = back
        if animate && previous != directory { navigationRevision = UUID() }
        explorerRowsDidChange.send(explorerVisibleItems)
    }

    @Published var explorerDisplayMode: ExplorerDisplayMode = .bubbles {
        didSet { resetExplorerTemporaryList() }
    }
    @Published var explorerTemporaryList = false
    var explorerShowsGraph: Bool { explorerDisplayMode == .bubbles && !explorerTemporaryList && explorerCategoryContext == nil }

    func resetExplorerTemporaryList() {
        if explorerTemporaryList { kindFilter = .all }
        if explorerTemporaryList { explorerTemporaryList = false }
        if bubbleRemainderPaths != nil { bubbleRemainderPaths = nil }
    }
    @Published var explorerShowsSmallItems = false
    @Published var explorerCategoryContext: ExplorerCategoryContext?
    @Published var cleanupIsAnalyzing = false
    @Published var cleanupProgress: CleanupAnalysisProgress?
    @Published var validatedCleanupReport: CleanupReport?
    @Published var duplicateIsAnalyzing = false
    @Published var duplicateProgress: DuplicateAnalysisProgress?
    @Published var duplicateReport: DuplicateAnalysisReport?
    @Published var duplicateSelectedIDs: Set<String> = []
    @Published var duplicateError: String?
    @Published var showingEmptyTrash = false
    @Published var emptyTrashStep: EmptyTrashStep = .inventory
    @Published private(set) var trashSummaryIsLoading = false
    @Published var trashSummary: TrashInventory?
    @Published var trashInventory: TrashInventory?
    @Published var emptyTrashConfirmation = ""
    @Published var emptyTrashResult: EmptyTrashResult?
    @Published var trashInventoryIsLoading = false
    @Published var applicationProtectionFilter = 0
    let inventory = InventoryPresentation()
    var applications: [InstalledApplication] { get { inventory.applications } set { inventory.applications = newValue } }
    @Published var applicationsAreLoading = false
    @Published var showingUninstall = false
    @Published var uninstallPlan: UninstallPlan?
    @Published var uninstallSelectedIDs: Set<String> = []
    @Published var uninstallIsWorking = false
    @Published var uninstallActionMessage = ""
    @Published var uninstallResult: UninstallResult?
    @Published private(set) var uninstallSizes: [String: InstallationSize] = [:]
    @Published var showingTrashConfirmation = false
    @Published var showingAccessIssues = false
    @Published var alertMessage: String?
    @Published private(set) var recoverableTrashBytes: Int64 = 0
    let scanStatus = ScanStatus()

    private let scanner = StorageScanner()
    private let cache = ScanCache()
    private let trashService = TrashService()
    private let applicationDiscovery = ApplicationDiscoveryService()
    let gameAdapter = LocalGameLibraryAdapter()
    @Published var managedGames: [ManagedGame] = []
    var applicationsByName: [InstalledApplication] { get { inventory.applicationsByName } set { inventory.applicationsByName = newValue } }
    var applicationsLargest: [InstalledApplication] { get { inventory.applicationsLargest } set { inventory.applicationsLargest = newValue } }
    var applicationsSmallest: [InstalledApplication] { get { inventory.applicationsSmallest } set { inventory.applicationsSmallest = newValue } }
    var gamesByName: [ManagedGame] { get { inventory.gamesByName } set { inventory.gamesByName = newValue } }
    var gamesLargest: [ManagedGame] { get { inventory.gamesLargest } set { inventory.gamesLargest = newValue } }
    var gamesSmallest: [ManagedGame] { get { inventory.gamesSmallest } set { inventory.gamesSmallest = newValue } }
    var installationSizes: [String: InstallationSize] { get { inventory.sizes } set { inventory.sizes = newValue } }
    var gameIcons: [String: NSImage] { get { inventory.gameIcons } set { inventory.gameIcons = newValue } }
    @Published private(set) var applicationIconRevision = UUID()
    private var applicationsTask: Task<Void, Never>?
    private var applicationsGeneration = UUID()
    private var volumeRefreshTask: Task<Void, Never>?
    private var volumeRefreshGeneration = UUID()
    private let uninstallService = UninstallService()
    private var scanTask: Task<Void, Never>?
    private var browseTask: Task<Void, Never>?
    private var cleanupTask: Task<Void, Never>?
    private var duplicateTask: Task<Void, Never>?
    let iconCache = SessionIconCache()
    var applicationIcons: [String: NSImage] { get { inventory.applicationIcons } set { inventory.applicationIcons = newValue } }
    var bubbleFrame: FolderBubbleFrame? { get { explorer.bubbleFrame } set { explorer.invalidate(); explorer.bubbleFrame = newValue } }
    var bubbleIsLoading: Bool { get { explorer.bubbleIsLoading } set { guard explorer.bubbleIsLoading != newValue else { return }; explorer.invalidate(); explorer.bubbleIsLoading = newValue } }
    var explorerHoveredID: String? { get { explorer.explorerHoveredID } set { guard explorer.explorerHoveredID != newValue else { return }; explorer.invalidate(); explorer.explorerHoveredID = newValue } }
    @Published var cleanupSelectedIDs: Set<String> = []
    @Published var cleanupActionMessage = ""
    private var maximumBubbles = 24
    private var bubbleAvailableDiameter = Double.infinity
    private var explorerHistory: [URL] = []
    private var explorerHistoryPosition = -1
    private var navigatingHistory = false
    var bubbleMessage: String { get { explorer.bubbleMessage } set { guard explorer.bubbleMessage != newValue else { return }; explorer.invalidate(); explorer.bubbleMessage = newValue } }
    @Published var bubbleRemainderPaths: Set<String>?
    private var bubbleTask: Task<Void, Never>?
    private var bubbleGeneration = UUID()
    private var autoScanAttempts: Set<String> = []
    private var browseGeneration = UUID()
    private var categoryNavigationGeneration = UUID()
    private var trashRefreshTask: Task<Void, Never>?
    private var trashNeedsRefresh = false
    private var trashCheckedAt = Date.distantPast
    private var trashAuthorization: TrashEmptyAuthorization?
    private var directoryIndexStore: DirectoryIndexStore?
    private var scanGeneration = UUID()
    private var requestedTrashPreflights: [TrashPreflightResult] = []
    private var trashRequestGeneration = UUID()
    private var encounteredApplicationURLs: Set<URL> = []

    init() {
        let mounted = StorageService.mountedVolumes()
        volumes = mounted
        selectedVolumeID = mounted.first(where: { $0.url.path == "/" })?.id ?? mounted.first?.id ?? "/"
        guided.attach(self)
    }

    var selectedVolume: StorageVolume? { volumes.first { $0.id == selectedVolumeID } }

    var displayedCategoryReport: CategoryReport? {
        if isScanning, let liveSummary { return liveSummary.categoryReport }
        if scanNeedsRefresh, let report = snapshot?.categoryReport {
            return CategoryReport(summaries: report.summaries, identifiedLogicalBytes: report.identifiedLogicalBytes,
                identifiedAllocatedBytes: report.identifiedAllocatedBytes, permissionErrors: report.permissionErrors,
                isComplete: false, generatedAt: report.generatedAt)
        }
        return snapshot?.categoryReport
    }

    var displayedCleanupReport: CleanupReport? { validatedCleanupReport ?? snapshot?.cleanupReport }

    var selectedItems: [FileSystemItem] {
        if sidebar == .explorer && explorerPendingDirectory != nil { return [] }
        return SelectionNormalizer.normalize(presentationItems.filter { selectedIDs.contains($0.id) })
    }

    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.allocatedSize } }
    var trashConfirmationItems: [FileSystemItem] { requestedTrashPreflights.map(\.item) }
    var trashConfirmationMessage: String {
        let size = ByteCountFormatter.storage.string(fromByteCount: trashConfirmationBytes)
        var text = "\(trashConfirmationItems.count) élément(s) · environ \(size) seront déplacés dans la Corbeille. L’espace sera libéré après son vidage."
        let data = requestedTrashPreflights.filter { $0.authorization == .manualApplicationData }
        if !data.isEmpty {
            text += "\n\nDonnées d’applications sélectionnées :\n" + data.prefix(3).map { $0.item.url.path }.joined(separator: "\n")
            text += "\n\nFermez les applications concernées avant de continuer. Ces données peuvent contenir des réglages, des modèles et des données locales. Certains éléments devront être retéléchargés. Cette action ne désinstalle pas l’application."
        }
        return text
    }
    var trashConfirmationBytes: Int64 { trashConfirmationItems.reduce(0) { $0 + $1.allocatedSize } }

    private var presentationItems: [FileSystemItem] {
        sidebar == .explorer ? explorerVisibleItems : visibleItems
    }

    var explorerVisibleItems: [FileSystemItem] {
        let key = ExplorerFilterKey(revision: explorerItemsRevision, query: searchText, size: sizeFilter, category: categoryFilter, order: sort, kind: kindFilter, remainder: bubbleRemainderPaths)
        if let memo = explorerFilterMemo, memo.key == key { return memo.items }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ordered: [FileSystemItem]
        if let prepared = explorerSortedSnapshot, explorerPreparedRevision == explorerItemsRevision {
            switch sort { case .allocated: ordered = prepared.largest; case .smallest: ordered = prepared.smallest; case .name: ordered = prepared.names; case .type: ordered = prepared.types; case .date: ordered = prepared.dates; case .path: ordered = prepared.paths }
        } else { ordered = explorerItems.sorted(by: comparator) }
        let filtered = ordered.filter { item in
            (bubbleRemainderPaths == nil || bubbleRemainderPaths!.contains(item.url.path)) &&
            (kindFilter == .all || item.isDirectory == (kindFilter == .folders)) &&
            item.allocatedSize >= sizeFilter.rawValue &&
            (categoryFilter == nil || item.category == categoryFilter) &&
            (query.isEmpty || item.name.lowercased().contains(query) || item.url.path.lowercased().contains(query))
        }
        explorerFilterMemo = (key, filtered)
        return filtered
    }

    var visibleItems: [FileSystemItem] {
        guard let snapshot else { return [] }
        let base: [FileSystemItem]
        if let currentDirectory {
            base = snapshot.directoryContents[currentDirectory.standardizedFileURL.path] ?? []
        } else {
            switch sidebar ?? .overview {
            case .largestFolders: base = snapshot.topDirectories
            case .largestFiles: base = snapshot.topFiles
            default: base = Array((snapshot.topFiles + snapshot.topDirectories).sorted { $0.allocatedSize > $1.allocatedSize }.prefix(500))
            }
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = base.filter { item in
            (kindFilter == .all || item.isDirectory == (kindFilter == .folders)) &&
            item.allocatedSize >= sizeFilter.rawValue &&
            (categoryFilter == nil || item.category == categoryFilter) &&
            (query.isEmpty || item.name.lowercased().contains(query) || item.url.path.lowercased().contains(query) || item.fileExtension.contains(query.replacingOccurrences(of: ".", with: "")))
        }
        return filtered.sorted(by: comparator)
    }

    private var comparator: (FileSystemItem, FileSystemItem) -> Bool {
        switch sort {
        case .allocated: { $0.allocatedSize > $1.allocatedSize }
        case .smallest: { $0.allocatedSize < $1.allocatedSize }
        case .name: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .type: { $0.category.rawValue < $1.category.rawValue }
        case .date: { ($0.modificationDate ?? .distantPast) > ($1.modificationDate ?? .distantPast) }
        case .path: { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        }
    }

    func filteredForDisplay(_ items: [FileSystemItem]) -> [FileSystemItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return items.filter { item in
            item.allocatedSize >= sizeFilter.rawValue &&
            (kindFilter == .all || item.isDirectory == (kindFilter == .folders)) &&
            (query.isEmpty || item.name.lowercased().contains(query) || item.url.path.lowercased().contains(query))
        }.sorted(by: comparator)
    }

    func startScan() {
        LocalDiagnostics.shared.record(action: "analyse du stockage")
        guard !isPreviewMode, let volume = selectedVolume, !isScanning, !operationsAreBusy else { return }
        let previousCount: Int?
        if let previous = snapshot, previous.root.standardizedFileURL.path == volume.url.standardizedFileURL.path, previous.completedAt != nil {
            previousCount = previous.progress.filesScanned + previous.progress.directoriesScanned
        } else {
            previousCount = nil
        }
        let previousSynchronization = stopIndexSynchronization(); indexFreshness = .updating; indexStatusMessage = "Analyse complète en cours…"
        explorerViewCache.clear()
        scanTask?.cancel()
        let generation = UUID()
        scanGeneration = generation
        selectedIDs.removeAll()
        if explorerCategoryContext != nil { categoryFilter = nil }
        explorerCategoryContext = nil
        autoScanAttempts.insert(volume.id)
        if sidebar != .explorer { currentDirectory = nil }
        else if currentDirectory == nil { currentDirectory = volume.url }
        if sidebar == .explorer {
            explorerIssues = []
            explorerIsLoading = false
        }
        isScanning = true
        liveSummary = nil
        validatedCleanupReport = nil
        guided.reset()
        duplicateReport = nil
        duplicateSelectedIDs.removeAll()
        scanStatus.begin(expectedItemCount: previousCount)
        snapshot = nil
        scanTask = Task { [weak self] in
            guard let self else { return }
            await previousSynchronization?.value
            guard !Task.isCancelled, generation == scanGeneration, selectedVolumeID == volume.id else { return }
            for await event in scanner.scan(root: volume.url, volumeID: volume.id) {
                guard !Task.isCancelled, generation == scanGeneration, selectedVolumeID == volume.id else { break }
                switch event {
                case .progress(let value): scanStatus.update(value)
                case .live(let value):
                    liveSummary = value
                    scanStatus.update(value.progress)
                    if sidebar == .explorer, let context = explorerCategoryContext {
                        presentCategoryReport(value.categoryReport, category: context.category, volumeID: value.volumeID)
                    } else if sidebar == .explorer, explorerPendingDirectory == nil,
                       currentDirectory?.standardizedFileURL.path == volume.url.standardizedFileURL.path,
                       !value.rootItems.isEmpty {
                        explorerItems = value.rootItems
                    }
                case .finalizing(let value): scanStatus.update(value, finalizing: true)
                case .update(let value): snapshot = value
                case .completed(let value):
                    snapshot = value
                    scanNeedsRefresh = false
                    scanStatus.update(value.progress)
                    isScanning = false
                    try? await cache.save(value)
                    guard generation == scanGeneration, selectedVolumeID == volume.id else { break }
                    if sidebar == .explorer, let context = explorerCategoryContext {
                        presentCategoryReport(value.categoryReport, category: context.category, volumeID: value.volumeID)
                    } else if sidebar == .explorer {
                        explorerViewCache.clear(); loadExplorerDirectory(explorerPendingDirectory ?? currentDirectory ?? volume.url)
                    }
                    if value.indexVersion == DirectoryIndexStore.schemaVersion { resumeIndexSynchronization() }
                    else { indexFreshness = .requiresScan; indexStatusMessage = value.issues.last?.message ?? "L’arborescence complète n’a pas pu être enregistrée."; scanNeedsRefresh = true }
                    if pendingCleanupAnalysis { calculateCleanup() }
                case .cancelled(let value):
                    snapshot = value
                    scanStatus.update(value.progress)
                    isScanning = false
                    if sidebar == .explorer, let context = explorerCategoryContext {
                        presentCategoryReport(value.categoryReport, category: context.category, volumeID: value.volumeID)
                    }
                }
            }
            if generation == scanGeneration, selectedVolumeID == volume.id {
                isScanning = false
            }
        }
    }

    func stopScan() {
        scanTask?.cancel()
        scanTask = nil
        scanGeneration = UUID()
        isScanning = false
        pendingCleanupAnalysis = false
        resumeIndexSynchronization()
    }

    func selectVolume(id: String) {
        guard volumes.contains(where: { $0.id == id }), !operationsAreBusy || isScanning else { return }
        if id == selectedVolumeID {
            if sidebar == .explorer { openExplorerStorage(id: id) }
            return
        }
        if isScanning { stopScan() }
        stopIndexSynchronization(); indexSynchronizedAt = nil; indexFreshness = .checking
        let generation = UUID()
        scanGeneration = generation
        explorerViewCache.clear()
        selectedVolumeID = id
        explorerHistory = []; explorerHistoryPosition = -1
        cleanupSelectedIDs.removeAll(); cleanupActionMessage = ""
        selectedIDs.removeAll()
        currentDirectory = nil
        browseTask?.cancel()
        browseGeneration = UUID()
        explorerItems = []
        explorerIssues = []
        encounteredApplicationURLs.removeAll()
        trashRequestGeneration = UUID()
        requestedTrashPreflights = []
        showingTrashConfirmation = false
        explorerCategoryContext = nil
        directoryIndexStore = nil
        bubbleTask?.cancel(); bubbleGeneration = UUID(); bubbleFrame = nil
        bubbleMessage = "Préparation du graphique…"
        snapshot = nil
        liveSummary = nil
        validatedCleanupReport = nil
        guided.reset()
        cleanupTask?.cancel()
        cleanupIsAnalyzing = false
        cancelDuplicateAnalysis()
        Task { [weak self] in await self?.restoreLastScan() }
        if sidebar == .explorer { openExplorerStorage(id: id) }
    }

    func refreshVolumes() {
        refreshTrashSummary()
        volumeRefreshTask?.cancel()
        let generation = UUID(); volumeRefreshGeneration = generation
        volumeRefreshTask = Task { [weak self] in
            let refreshed = await Task.detached(priority: .utility) { StorageService.mountedVolumes() }.value
            guard let self, !Task.isCancelled, generation == volumeRefreshGeneration else { return }
            applyRefreshedVolumes(refreshed)
        }
    }

    private func applyRefreshedVolumes(_ refreshed: [StorageVolume]) {
        let previousRoot = selectedVolume?.url
        let previousMounts = Set(volumes.map { $0.id + "|" + $0.url.path })
        if previousMounts != Set(refreshed.map { $0.id + "|" + $0.url.path }) { explorerViewCache.clear() }
        volumes = refreshed
        if !refreshed.contains(where: { $0.id == selectedVolumeID }) {
            explorerViewCache.clear()
            stopScan(); stopIndexSynchronization(); indexFreshness = .disconnected; indexStatusMessage = "Le stockage a été déconnecté."
            browseTask?.cancel(); browseGeneration = UUID()
            bubbleTask?.cancel(); bubbleGeneration = UUID(); bubbleFrame = nil
            currentDirectory = nil; explorerItems = []; snapshot = nil; liveSummary = nil; guided.reset()
            choosingExplorerStorage = true
            storageChoiceMessage = "Le stockage actif a été déconnecté. Choisissez un autre stockage."
        } else if previousRoot != selectedVolume?.url {
            stopScan(); stopIndexSynchronization(); scanGeneration = UUID()
            browseTask?.cancel(); browseGeneration = UUID(); directoryIndexStore = nil
            snapshot = nil; liveSummary = nil; currentDirectory = nil; explorerItems = []; bubbleFrame = nil
            cleanupTask?.cancel(); validatedCleanupReport = nil; guided.reset(); cancelDuplicateAnalysis()
            selectedIDs.removeAll(); cleanupSelectedIDs.removeAll()
            indexFreshness = .requiresScan; scanNeedsRefresh = true
            indexStatusMessage = "Le point de montage a changé. Une analyse complète vérifie cette nouvelle racine."
            if sidebar == .explorer { openExplorerStorage(id: selectedVolumeID) }
            Task { [weak self] in await self?.restoreLastScan() }
        }
    }

    func enterExplorer() {
        refreshVolumes()
        let local = volumes.filter(\.isLocal)
        if local.count == 1, let volume = local.first { openExplorerStorage(id: volume.id) }
        else { showExplorerStorages() }
    }

    func showExplorerStorages() {
        browseTask?.cancel(); browseGeneration = UUID()
        bubbleTask?.cancel(); bubbleGeneration = UUID()
        explorerIsLoading = false; bubbleIsLoading = false
        choosingExplorerStorage = true
        storageChoiceMessage = volumes.contains(where: \.isLocal) ? "Choisissez un stockage pour ouvrir sa racine." : "Aucun stockage local accessible. Branchez un disque puis actualisez."
    }

    func openExplorerStorage(id: String) {
        guard !operationsAreBusy || isScanning, let volume = volumes.first(where: { $0.id == id && $0.isLocal }) else { return }
        if id != selectedVolumeID { selectVolume(id: id); return }
        choosingExplorerStorage = false
        explorerHistory = []; explorerHistoryPosition = -1
        resetSectionFilters(); resetExplorerTemporaryList()
        storageChoiceMessage = "Racine ouverte · historique et filtres de l’explorateur réinitialisés."
        currentDirectory = volume.url
        loadExplorerRoot()
    }

    func installationSize(at url: URL, declaredBytes: Int64? = nil) -> InstallationSize {
        if let measured = installationSizes[url.standardizedFileURL.path], measured.state != .unavailable || declaredBytes == nil { return measured }
        return InstallationSize(bytes: declaredBytes, state: declaredBytes == nil ? .calculating : .declared)
    }

    func loadApplications() {
        if isPreviewMode { return }
        applicationsTask?.cancel()
        let generation = UUID(); applicationsGeneration = generation
        applicationsAreLoading = true
        let visibleApplications = explorerItems.filter { $0.isDirectory && $0.fileExtension == "app" }.map(\.url)
        let additional = Array(encounteredApplicationURLs.union(visibleApplications))
        applicationsTask = Task { [weak self] in
            guard let self else { return }
            async let foundApps = applicationDiscovery.discover(additionalURLs: additional)
            async let foundGames = gameAdapter.detect()
            let (discovered, games) = await (foundApps, foundGames)
            guard !Task.isCancelled, applicationsGeneration == generation else { return }
            let unchanged = Set(discovered.filter { next in applications.contains { $0.id == next.id && $0.version == next.version && $0.bundleIdentity == next.bundleIdentity } }.map(\.id))
            applicationIcons = applicationIcons.filter { unchanged.contains($0.key) }
            iconCache.refreshValidation()
            applications = discovered
            managedGames = games
            let paths = Set((discovered.map(\.bundleURL) + games.map(\.installURL)).map { $0.standardizedFileURL.path })
            installationSizes = installationSizes.filter { paths.contains($0.key) }
            applicationIcons = applicationIcons.filter { paths.contains($0.key) }
            gameIcons = gameIcons.filter { key, _ in games.contains { $0.id == key } }
            await prepareInstallationOrder(generation: generation)
            guard !Task.isCancelled, applicationsGeneration == generation else { return }
            applicationIconRevision = UUID()
            applicationsAreLoading = false
            // Both inventories share ONE bounded group, never four simultaneous directory walks.
            await InstallationSizeService.measureAll(discovered.map(\.bundleURL) + games.map(\.installURL)) { [weak self] batch in
                await self?.publishInstallationSizes(batch, generation: generation)
            }
        }
    }

    func loadApplicationIcon(_ application: InstalledApplication) async {
        let image = await iconCache.load(for: application.bundleURL, version: application.version)
        guard !Task.isCancelled, applications.contains(where: { $0.id == application.id && $0.bundleIdentity == application.bundleIdentity && $0.version == application.version }) else { return }
        applicationIcons[application.bundleURL.path] = image
        inventory.trimInactiveIcons()
    }

    func loadGameIcon(_ game: ManagedGame) async {
        let root = game.installURL
        let bundle = await Task.detached(priority: .utility) { () -> URL? in
            if root.pathExtension == "app" { return root }
            return (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey]))?.prefix(100).first {
                $0.pathExtension == "app" && (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
            }
        }.value
        guard let bundle else { return }
        let image = await iconCache.load(for: bundle)
        guard !Task.isCancelled, managedGames.contains(where: { $0.id == game.id && $0.manifestIdentity == game.manifestIdentity }) else { return }
        gameIcons[game.id] = image
    }

    private func publishInstallationSizes(_ batch: [String: InstallationSize], generation: UUID) async {
        guard applicationsGeneration == generation else { return }
        installationSizes.merge(batch) { _, new in new }
        await prepareInstallationOrder(generation: generation)
    }

    private func prepareInstallationOrder(generation: UUID) async {
        let apps = applications, games = managedGames, sizes = installationSizes
        let prepared = await Task.detached(priority: .utility) {
            func before(_ left: Int64?, _ right: Int64?, small: Bool) -> Bool? {
                if (left == nil) != (right == nil) { return left != nil }
                if left != right { return small ? (left ?? 0) < (right ?? 0) : (left ?? 0) > (right ?? 0) }
                return nil
            }
            func appOrder(_ small: Bool) -> [InstalledApplication] {
                apps.sorted { before(sizes[$0.bundleURL.path]?.bytes, sizes[$1.bundleURL.path]?.bytes, small: small)
                    ?? ($0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending) }
            }
            func gameOrder(_ small: Bool) -> [ManagedGame] {
                games.sorted { before(sizes[$0.installURL.path]?.bytes ?? $0.estimatedBytes, sizes[$1.installURL.path]?.bytes ?? $1.estimatedBytes, small: small)
                    ?? ($0.name.localizedStandardCompare($1.name) == .orderedAscending) }
            }
            return (apps.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }, appOrder(false), appOrder(true),
                games.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, gameOrder(false), gameOrder(true))
        }.value
        guard applicationsGeneration == generation else { return }
        (applicationsByName, applicationsLargest, applicationsSmallest, gamesByName, gamesLargest, gamesSmallest) = prepared
        inventory.revision = UUID()
    }

    func prepareUninstall(_ application: InstalledApplication) {
        uninstallActionMessage = ""
        guard !operationsAreBusy else { alertMessage = "Terminez l’opération en cours avant de préparer une désinstallation."; return }
        showingUninstall = true
        uninstallIsWorking = true
        uninstallPlan = nil
        uninstallResult = nil
        uninstallSizes = [:]
        uninstallSelectedIDs = []
        Task { [weak self] in
            guard let self else { return }
            let plan = await uninstallService.makePlan(for: application)
            uninstallPlan = plan
            uninstallSelectedIDs = plan.defaultCandidateIDs
            uninstallIsWorking = false
        }
    }

    func prepareUninstall(item: FileSystemItem) {
        guard !operationsAreBusy else { alertMessage = "Terminez l’opération en cours avant de préparer une désinstallation."; return }
        guard item.isDirectory, item.fileExtension == "app" else { return }
        if let known = applications.first(where: { $0.bundleURL.standardizedFileURL.path == item.url.standardizedFileURL.path }) {
            prepareUninstall(known)
        } else {
            showingUninstall = true
            uninstallIsWorking = true
            uninstallPlan = nil
            uninstallResult = nil
            Task { [weak self] in
                guard let self else { return }
                guard let discovered = await applicationDiscovery.application(at: item.url) else {
                    showingUninstall = false
                    uninstallIsWorking = false
                    alertMessage = "Cette application n’a pas pu être identifiée de façon sûre."
                    return
                }
                uninstallIsWorking = false
                prepareUninstall(discovered)
            }
        }
    }

    func performUninstall(requestQuitIfRunning: Bool = true, allowFinderAuthorization: Bool = false) {
        LocalDiagnostics.shared.record(action: "désinstallation d’application")
        guard let plan = uninstallPlan, plan.canProceed, !uninstallIsWorking else { return }
        guard !operationsAreBusy else {
            uninstallActionMessage = "Terminez ou annulez l’analyse et les autres opérations en cours avant de continuer cette désinstallation."
            return
        }
        uninstallActionMessage = ""
        // Folder metadata alone is not an installation's size. Carry the current
        // measured estimates into the operation without changing any file identities.
        let operationPlan = UninstallPlan(application: plan.application, candidates: plan.candidates.map { candidate in
            UninstallCandidate(url: candidate.url, group: candidate.group, reason: candidate.reason,
                allocatedBytesUpperBound: uninstallSizes[candidate.id]?.bytes ?? (candidate.isDirectory ? 0 : candidate.allocatedBytesUpperBound),
                isDirectory: candidate.isDirectory, isPackage: candidate.isPackage, expectedIdentity: candidate.expectedIdentity,
                isRemovable: candidate.isRemovable, isSelectedByDefault: candidate.isSelectedByDefault)
        }, isRunning: plan.isRunning, blockingReason: plan.blockingReason, generatedAt: plan.generatedAt)
        uninstallIsWorking = true
        uninstallResult = nil
        Task { [weak self] in
            guard let self else { return }
            let result = await uninstallService.uninstall(
                operationPlan,
                selectedCandidateIDs: uninstallSelectedIDs,
                requestQuitIfRunning: requestQuitIfRunning,
                allowFinderAuthorization: allowFinderAuthorization
            )
            uninstallResult = result
            uninstallIsWorking = false
            if result.bundleResult?.status == .trashed {
                refreshTrashSummary(force: true)
                recoverableTrashBytes += result.recoverableBytesUpperBound
                let trashedPaths = Set(
                    ([result.bundleResult].compactMap { $0 } + result.associatedResults)
                        .filter { $0.status == .trashed }
                        .map { $0.originalURL.standardizedFileURL.path }
                )
                let removedItems = operationPlan.candidates.compactMap { candidate -> FileSystemItem? in
                    guard trashedPaths.contains(candidate.url.standardizedFileURL.path) else { return nil }
                    return FileSystemItem(
                        url: candidate.url,
                        logicalSize: candidate.allocatedBytesUpperBound,
                        allocatedSize: candidate.allocatedBytesUpperBound,
                        isDirectory: candidate.isDirectory,
                        isPackage: candidate.isPackage,
                        category: candidate.group == .applicationBundle ? .application : .applicationData,
                        safety: .review
                    )
                }
                if !removedItems.isEmpty {
                    removeFromSnapshot(removedItems)
                    if let directoryIndexStore {
                        for item in removedItems where item.isDirectory {
                            _ = try? await directoryIndexStore.removeSubtree(at: item.url.path)
                        }
                    }
                    selectedIDs.subtract(trashedPaths)
                    if sidebar == .explorer, let directory = currentDirectory {
                        loadExplorerDirectory(directory)
                    }
                }
                refreshVolumes()
                loadApplications()
                validatedCleanupReport = nil
                duplicateReport = nil
            }
        }
    }

    func measureUninstallPlan() async {
        guard let plan = uninstallPlan, uninstallResult == nil else { return }
        uninstallSizes = Dictionary(plan.candidates.map { candidate in
            (candidate.id, candidate.isDirectory
                ? (candidate.group == .applicationBundle ? installationSize(at: candidate.url) : InstallationSize(state: candidate.isRemovable ? .calculating : .unavailable))
                : InstallationSize(bytes: candidate.allocatedBytesUpperBound, state: .measured))
        }, uniquingKeysWith: { _, latest in latest })
        await InstallationSizeService.measureAll(plan.candidates.filter { $0.isDirectory && $0.isRemovable }.map(\.url)) { [weak self] batch in
            await self?.publishUninstallSizes(batch, generatedAt: plan.generatedAt)
        }
    }

    private func publishUninstallSizes(_ batch: [String: InstallationSize], generatedAt: Date) {
        guard uninstallPlan?.generatedAt == generatedAt, uninstallResult == nil, !Task.isCancelled else { return }
        uninstallSizes.merge(batch) { _, new in new }
    }

    func uninstallSelectionSummary(_ plan: UninstallPlan) -> String {
        let selected = plan.candidates.filter { $0.group == .applicationBundle || uninstallSelectedIDs.contains($0.id) }
        return uninstallSizeSummary(paths: selected.map { $0.url.path })
    }

    func uninstallResultSummary(_ result: UninstallResult) -> String {
        let moved = ([result.bundleResult].compactMap { $0 } + result.associatedResults).filter { $0.status == .trashed }
        guard !moved.isEmpty else { return result.status == .notConfirmed ? "Déplacement non confirmé. Vérifiez l’inventaire avant de réessayer." : "Aucun déplacement confirmé par StorageScope." }
        return uninstallSizeSummary(paths: moved.map { $0.originalURL.path })
    }

    private func uninstallSizeSummary(paths: [String]) -> String {
        let sizes = paths.compactMap { uninstallSizes[$0] }
        guard sizes.count == paths.count, sizes.allSatisfy({ $0.bytes != nil }) else {
            return "Taille totale encore indisponible. L’espace libre est recalculé après vidage de la corbeille."
        }
        let total = sizes.reduce(Int64(0)) { sum, size in
            let value = size.bytes ?? 0
            return sum > Int64.max - value ? Int64.max : sum + value
        }
        let partial = sizes.contains { $0.state != .measured }
        return (partial ? "Estimation partielle : " : "Taille mesurée : ") + ByteCountFormatter.storage.string(fromByteCount: total)
            + ". L’espace libre dépend du vidage de la corbeille et du partage des blocs APFS."
    }

    func prepareEmptyTrash() {
        guard !trashInventoryIsLoading, emptyTrashStep != .running else { return }
        showingEmptyTrash = true
        emptyTrashStep = .inventory
        trashInventory = trashSummary
        emptyTrashResult = nil
        emptyTrashConfirmation = ""
        trashInventoryIsLoading = trashInventory == nil
        refreshTrashSummary(force: true)
    }

    func emptyTrashPermanently(_ inventory: TrashInventory) {
        guard !operationsAreBusy, !inventory.items.isEmpty, !inventory.wasCancelled else { return }
        trashAuthorization = TrashEmptyAuthorization.confirm(inventory)
        guard let authorization = trashAuthorization else { return }
        trashAuthorization = nil
        emptyTrashStep = .running
        Task { [weak self] in
            guard let self else { return }
            let result = await trashService.emptyTrash(inventory, authorization: authorization, volumes: volumes)
            emptyTrashResult = result
            emptyTrashStep = .result
            if result.deletedBytesUpperBound > 0 { invalidateExplorerCacheAfterMutation() }
            refreshTrashSummary(force: true)
            recoverableTrashBytes = max(0, recoverableTrashBytes - result.deletedBytesUpperBound)
            refreshVolumes()
            validatedCleanupReport = displayedCleanupReport?.removing(paths: inventory.items.map(\.trashRoot.path))
            duplicateReport = nil
            if let old = snapshot {
                snapshot = ScanSnapshot(
                    root: old.root,
                    progress: old.progress,
                    topFiles: old.topFiles,
                    topDirectories: old.topDirectories,
                    directoryContents: old.directoryContents,
                    issues: old.issues,
                    cleanupReport: nil,
                    completedAt: old.completedAt,
                    scanID: old.scanID,
                    volumeID: old.volumeID,
                    indexVersion: old.indexVersion,
                    categoryReport: CategoryReport(
                        summaries: old.categoryReport.summaries,
                        identifiedLogicalBytes: old.categoryReport.identifiedLogicalBytes,
                        identifiedAllocatedBytes: old.categoryReport.identifiedAllocatedBytes,
                        permissionErrors: old.categoryReport.permissionErrors,
                        isComplete: false,
                        generatedAt: Date()
                    )
                )
            }
        }
    }

    private var pendingCleanupAnalysis = false

    func calculateCleanup() {
        guard !cleanupIsAnalyzing else { return }
        guard let report = displayedCleanupReport else {
            pendingCleanupAnalysis = true
            if !isScanning { startScan() }
            return
        }
        pendingCleanupAnalysis = false
        cleanupTask?.cancel()
        cleanupIsAnalyzing = true
        cleanupProgress = CleanupAnalysisProgress(phase: .preparing, completedUnits: 0, totalUnits: 1)
        let service = CleanupAnalysisService()
        cleanupTask = Task { [weak self] in
            guard let self else { return }
            for await event in service.analyze(report) {
                guard !Task.isCancelled else { break }
                switch event {
                case .progress(let progress): cleanupProgress = progress
                case .completed(let value):
                    validatedCleanupReport = value
                    cleanupIsAnalyzing = false
                    cleanupProgress = nil
                    guided.analyze()
                case .cancelled:
                    cleanupIsAnalyzing = false
                    cleanupProgress = nil
                }
            }
            cleanupIsAnalyzing = false
        }
    }

    func cancelCleanup() {
        cleanupTask?.cancel()
        cleanupTask = nil
        cleanupIsAnalyzing = false
        cleanupProgress = nil
        pendingCleanupAnalysis = false
    }

    func startDuplicateAnalysis(minimumSize: Int64 = 1, directory: URL? = nil) {
        guard let volume = selectedVolume, !duplicateIsAnalyzing else { return }
        resetSectionFilters()
        duplicateTask?.cancel()
        duplicateReport = nil
        duplicateError = nil
        duplicateSelectedIDs.removeAll()
        duplicateIsAnalyzing = true
        duplicateProgress = DuplicateAnalysisProgress()
        let service = DuplicateAnalysisService()
        duplicateTask = Task { [weak self] in
            guard let self else { return }
            for await event in service.events(root: directory ?? volume.url, minimumSize: minimumSize) {
                guard !Task.isCancelled, selectedVolumeID == volume.id else { break }
                switch event {
                case .progress(let progress): duplicateProgress = progress
                case .completed(let report):
                    duplicateReport = report
                    duplicateProgress = report.progress
                    duplicateIsAnalyzing = false
                case .cancelled(let progress):
                    duplicateProgress = progress
                    duplicateIsAnalyzing = false
                case .failed(let message):
                    duplicateError = message
                    duplicateIsAnalyzing = false
                }
            }
            duplicateIsAnalyzing = false
        }
    }

    func cancelDuplicateAnalysis() {
        duplicateTask?.cancel()
        duplicateTask = nil
        duplicateIsAnalyzing = false
    }

    func setDuplicateSelected(_ file: DuplicateFile, in group: DuplicateGroup, selected: Bool) {
        if selected {
            let selectedInGroup = group.files.filter { duplicateSelectedIDs.contains($0.id) }.count
            guard selectedInGroup < group.files.count - group.minimumCopiesToKeep else {
                alertMessage = "Conservez au moins une copie de chaque groupe de doublons."
                return
            }
            duplicateSelectedIDs.insert(file.id)
        } else {
            duplicateSelectedIDs.remove(file.id)
        }
    }

    func trashSelectedDuplicates() {
        guard let report = duplicateReport else { return }
        let selectedIDs = duplicateSelectedIDs
        guard !selectedIDs.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let service = DuplicateAnalysisService()
                var validatedItems: [FileSystemItem] = []
                for group in report.groups {
                    let groupSelection = Set(group.files.map(\.id).filter { selectedIDs.contains($0) })
                    guard !groupSelection.isEmpty else { continue }
                    validatedItems.append(contentsOf: try await service.validatedTrashItems(
                        in: group, selectedFileIDs: groupSelection
                    ))
                }
                guard !Task.isCancelled, !validatedItems.isEmpty else { return }
                requestTrash(items: validatedItems)
            } catch {
                duplicateError = error.localizedDescription
                alertMessage = "Les doublons ont changé depuis l’analyse : \(error.localizedDescription)"
            }
        }
    }

    @Published private(set) var isRestoringIndex = false
    private var restoredIndexVolumeID: String?
    private var indexRestoreFailed = false
    private var indexRestoreGeneration = UUID()

    func restoreLastScan() async {
        guard !isPreviewMode, let volume = selectedVolume else { return }
        let generation = scanGeneration
        let restoreGeneration = UUID(); indexRestoreGeneration = restoreGeneration
        isRestoringIndex = true
        defer { if indexRestoreGeneration == restoreGeneration { isRestoringIndex = false } }
        let result = await Task.detached(priority: .userInitiated) { () -> Result<ScanSnapshot?, Error> in
            do {
                let store = try DirectoryIndexStore(volumeID: volume.id, root: volume.url)
                return .success(try await store.treeState()?.snapshot)
            } catch { return .failure(error) }
        }.value
        let restored: ScanSnapshot?
        var restorationError: Error?
        switch result {
        case .success(let value): restored = value
        case .failure(let error): restored = nil; restorationError = error
        }
        var legacy: ScanSnapshot?
        if restored == nil {
            do { legacy = try await cache.load(volumeID: volume.id) }
            catch { restorationError = restorationError ?? error }
        }
        if legacy == nil, restored == nil, let oldID = volume.legacyCacheID { legacy = try? await cache.load(volumeID: oldID) }
        if let old = legacy, old.volumeID != volume.id {
            legacy = ScanSnapshot(root: old.root, progress: old.progress, topFiles: old.topFiles, topDirectories: old.topDirectories, directoryContents: old.directoryContents, issues: old.issues, cleanupReport: old.cleanupReport, completedAt: old.completedAt, scanID: old.scanID, volumeID: volume.id, indexVersion: old.indexVersion, categoryReport: old.categoryReport)
        }
        guard !Task.isCancelled, generation == scanGeneration, indexRestoreGeneration == restoreGeneration, selectedVolumeID == volume.id, !isScanning else { return }
        restoredIndexVolumeID = volume.id
        indexRestoreFailed = restorationError != nil
        if snapshot == nil { snapshot = restored ?? (legacy?.root.standardizedFileURL.path == volume.url.standardizedFileURL.path ? legacy : nil) }
        if let restorationError {
            LocalDiagnostics.shared.record(action: "restauration de l’index conservé", error: restorationError)
            indexFreshness = .requiresScan; scanNeedsRefresh = true
            indexStatusMessage = "L’analyse enregistrée est conservée mais ne peut pas être lue. Vérifiez les accès ; aucune nouvelle analyse complète n’a été lancée."
            return
        }
        resumeIndexSynchronization()
    }

    private func analyzeUnindexedVolumeIfNeeded(_ volumeID: String) async {
        // Missing sizes in one folder never invalidate a completed disk scan.
        // Finish restoration before considering the very first automatic scan.
        if restoredIndexVolumeID != volumeID || isRestoringIndex { await restoreLastScan() }
        guard selectedVolumeID == volumeID, restoredIndexVolumeID == volumeID,
              !isRestoringIndex, !indexRestoreFailed, snapshot?.completedAt == nil,
              !isScanning, !operationsAreBusy, !autoScanAttempts.contains(volumeID) else { return }
        autoScanAttempts.insert(volumeID)
        startScan()
    }

    func open(_ item: FileSystemItem) { NSWorkspace.shared.open(item.url) }
    func reveal(_ item: FileSystemItem) { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }

    func copyPath(_ item: FileSystemItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.url.path, forType: .string)
    }

    func copyName(_ item: FileSystemItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.name, forType: .string)
    }

    func activate(_ item: FileSystemItem) {
        guard explorerPendingDirectory == nil || sidebar != .explorer else { return }
        if item.isDirectory {
            if sidebar == .explorer {
                navigationAnchor = .center
                loadExplorerDirectory(item.url)
            } else {
                currentDirectory = item.url
                selectedIDs.removeAll()
            }
        } else { reveal(item) }
    }

    func showPackageContents(_ item: FileSystemItem) {
        guard item.isDirectory, item.isPackage else { return }
        loadExplorerDirectory(item.url, allowPackageTraversal: true)
    }

    func loadExplorerRoot() {
        guard let volume = selectedVolume else { return }
        sidebar = .explorer
        navigationBack = true; navigationAnchor = .center
        loadExplorerDirectory(volume.url)
    }

    func refreshExplorerView() {
        explorerViewCache.clear()
        guard let destination = explorerPendingDirectory ?? currentDirectory ?? selectedVolume?.url else { return }
        loadExplorerDirectory(destination)
    }

    func loadExplorerDirectory(_ directory: URL, allowPackageTraversal: Bool = false) {
        resetExplorerTemporaryList()
        if isPreviewMode { return }
        guard let volume = selectedVolume else { return }
        saveExplorerView()
        browseTask?.cancel(); bubbleTask?.cancel(); bubbleGeneration = UUID()
        let generation = UUID(); browseGeneration = generation
        let directory = directory.standardized
        let key = explorerCacheKey(directory)
        let cached = explorerViewCache.get(key)
        let back = navigationBack
        let recordHistory = !navigatingHistory
        navigationBack = false
        let maximum = maximumBubbles, diameter = bubbleAvailableDiameter
        let layout = explorerLayoutKey
        if explorerCategoryContext != nil { explorerCategoryContext = nil }
        explorerVisited = 0; explorerIssues = []
        explorerPendingDirectory = directory
        explorerIsLoading = true; bubbleIsLoading = false; explorerLoaderVisible = false
        loaderTask?.cancel()
        if cached == nil {
            loaderTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, let self, browseGeneration == generation, explorerIsLoading else { return }
                explorerLoaderVisible = true
            }
        }
        if let cached {
            // Warm navigation is a single synchronous publication, before any
            // queued UI/layout work or background metadata revalidation.
            publishExplorerView(cached, directory: directory, back: back, animate: true, recordHistory: recordHistory)
        }
        browseTask = Task { [weak self] in
                guard let self else { return }
                @MainActor func isCurrent() -> Bool { !Task.isCancelled && selectedVolumeID == volume.id && browseGeneration == generation }
                defer { if browseGeneration == generation { explorerIsLoading = false; explorerLoaderVisible = false; explorerPendingDirectory = nil; loaderTask?.cancel() } }
                if cached != nil { try? await Task.sleep(for: .milliseconds(180)) }
                guard isCurrent() else { return }
                do {
                let store: DirectoryIndexStore
                if let existing = directoryIndexStore, existing.volumeID == volume.id, existing.root == volume.url.standardized { store = existing }
                else { store = try await Task.detached(priority: .userInitiated) { try DirectoryIndexStore(volumeID: volume.id, root: volume.url) }.value }
                guard isCurrent() else { return }
                directoryIndexStore = store
                if cached == nil, let indexed = try await store.indexedChildren(of: directory) {
                    let frame = try await store.bubbleFrame(forPath: directory.path, partial: indexFreshness != .current, items: indexed, maximumVisible: maximum, availableDiameter: diameter)
                    let view = await Task.detached { ExplorerViewSnapshot(items: indexed, frame: frame, layout: layout) }.value
                    guard isCurrent() else { return }
                    explorerViewCache.put(key, view)
                    publishExplorerView(view, directory: directory, back: back, animate: true, recordHistory: recordHistory)
                    try? await Task.sleep(for: .milliseconds(180))
                    guard isCurrent() else { return }
                }
                let browser = DirectoryBrowserService(volumeID: volume.id, root: volume.url, indexStore: store)
                var pending: [FileSystemItem] = []
                var issues: [ScanIssue] = []
                for await event in browser.browse(directory: directory, options: DirectoryBrowseOptions(includeHidden: true, batchSize: 256, allowPackageTraversal: allowPackageTraversal)) {
                    guard isCurrent() else { return }
                    switch event {
                    case .started: break
                    case .batch(_, let items): pending.append(contentsOf: items); explorerVisited = pending.count
                    case .issue(let issue): if issues.count < 200 { issues.append(issue) }
                    case .completed:
                        if !issues.isEmpty && pending.isEmpty {
                            explorerIssues = issues; bubbleMessage = issues.first?.message ?? "Dossier inaccessible."
                            if cached != nil { explorerItems = []; bubbleFrame = nil }
                            return
                        }
                        let partial = scanNeedsRefresh || isScanning || snapshot?.completedAt == nil || !issues.isEmpty
                        do {
                            let frame = try await store.bubbleFrame(forPath: directory.path, partial: partial, items: pending, maximumVisible: maximum, availableDiameter: diameter)
                            let preparedItems = pending
                            let view = await Task.detached { ExplorerViewSnapshot(items: preparedItems, frame: frame, layout: layout, selection: cached?.selection ?? [], scroll: cached?.scroll ?? .nan) }.value
                            guard isCurrent() else { return }
                            explorerViewCache.put(key, view)
                            explorerIssues = issues
                            if cached?.items != view.items || cached?.layout != layout { publishExplorerView(view, directory: directory, back: back, animate: cached == nil, recordHistory: recordHistory) }
                            else { bubbleFrame = frame }
                            if frame.totalBytes == nil { await analyzeUnindexedVolumeIfNeeded(volume.id) }
                        } catch { if isCurrent() { bubbleMessage = error.localizedDescription } }
                    case .cancelled: return
                    }
                }
                } catch {
                    if isCurrent() { explorerIssues = [ScanIssue(path: directory.path, message: error.localizedDescription, isPermissionError: false)]; bubbleMessage = error.localizedDescription }
                }
        }
    }

    func requestTrashSelection() {
        guard explorerPendingDirectory == nil || sidebar != .explorer else { return }
        requestTrash(items: selectedItems)
    }

    func requestTrash(items: [FileSystemItem]) {
        guard explorerPendingDirectory == nil || sidebar != .explorer else { return }
        guard !operationsAreBusy else { return }
        let generation = UUID()
        trashRequestGeneration = generation
        requestedTrashPreflights = []
        let normalized = SelectionNormalizer.normalize(items)
        guard !normalized.isEmpty else { return }
        let applications = normalized.filter { $0.isDirectory && $0.fileExtension == "app" }
        if applications.count == 1, normalized.count == 1 {
            prepareUninstall(item: applications[0])
            return
        }
        if !applications.isEmpty {
            alertMessage = "Une sélection contenant une application ne peut pas utiliser la suppression générique. Désinstallez chaque application séparément."
            return
        }
        if let blocked = normalized.first(where: { !$0.canRequestTrash }) {
            alertMessage = blocked.url.path + "\n\n" + (DeletionSafetyPolicy.selectionBlockingReason(blocked.url, isDirectory: blocked.isDirectory)
                ?? "Cet élément doit être rechargé et vérifié avant sa mise à la corbeille.")
        } else {
            Task { [weak self] in
                guard let self else { return }
                var preflights: [TrashPreflightResult] = []
                for item in normalized {
                    let authorization: TrashAuthorization = DeletionSafetyPolicy.requiresApplicationDataReview(item.url) ? .manualApplicationData : .userSelection
                    preflights += await trashService.preflight([item], authorization: authorization)
                }
                guard generation == trashRequestGeneration else { return }
                let failures = preflights.filter { !$0.isReady }
                guard failures.isEmpty else {
                    alertMessage = "La suppression a été bloquée avant confirmation.\n"
                        + failures.prefix(3).compactMap(\.errorDescription).joined(separator: "\n")
                    return
                }
                requestedTrashPreflights = preflights
                showingTrashConfirmation = true
            }
        }
    }

    func confirmTrash() {
        let preflights = requestedTrashPreflights
        let items = preflights.map(\.item)
        guard !preflights.isEmpty, !operationsAreBusy else { return }
        trashIsWorking = true
        showingTrashConfirmation = false
        requestedTrashPreflights = []
        trashRequestGeneration = UUID()
        Task {
            defer { trashIsWorking = false }
            let results = await trashService.trashWithResults(preflights)
            let trashedPaths = Set(results.filter { $0.status == .trashed }.map { $0.originalURL.standardizedFileURL.path })
            let succeeded = items.filter { trashedPaths.contains($0.url.standardizedFileURL.path) }
            if !succeeded.isEmpty {
                recoverableTrashBytes += results.reduce(0) {
                    $0 + ($1.status == .trashed ? $1.allocatedBytesUpperBound : 0)
                }
                await forget(succeeded)
                if sidebar == .explorer, let directory = currentDirectory {
                    loadExplorerDirectory(directory)
                }
            }
            let failures = results.filter { $0.status == .failed }
            alertMessage = "\(succeeded.count) élément(s) dans la Corbeille, \(failures.count) échec(s). L’espace sera libéré après vidage de la Corbeille.\n" + failures.prefix(3).compactMap(\.errorDescription).joined(separator: "\n")
        }
    }

    /// Items that have just left their place, whatever screen asked for it.
    private func forget(_ items: [FileSystemItem]) async {
        let remaining = displayedCleanupReport?.removing(paths: items.map(\.url.path))
        refreshTrashSummary(force: true)
        removeFromSnapshot(items)
        if let directoryIndexStore {
            for item in items where item.isDirectory {
                _ = try? await directoryIndexStore.removeSubtree(at: item.url.path)
            }
        }
        selectedIDs.removeAll()
        duplicateSelectedIDs.removeAll()
        duplicateReport = nil
        validatedCleanupReport = remaining
        refreshVolumes()
    }

    func registerGuidedRemoval(_ findings: [GuidedFinding]) async {
        guard !findings.isEmpty else { return }
        recoverableTrashBytes = findings.reduce(recoverableTrashBytes) { $0 + $1.size.reclaimableBytes }
        await forget(findings.map(\.item))
        cleanupSelectedIDs.subtract(findings.map(\.id))
    }

    func invalidateExplorerCacheAfterMutation() {
        explorerViewCache.clear(); explorerFilterMemo = nil; scanNeedsRefresh = true
        indexFreshness = .updating; indexStatusMessage = "Vérification du stockage après modification…"
    }

    private func removeFromSnapshot(_ items: [FileSystemItem]) {
        invalidateExplorerCacheAfterMutation()
        guard let old = snapshot else { return }
        let normalized = SelectionNormalizer.normalize(items)
        let removed = Set(normalized.map(\.id))
        let removedDirectoryPaths = normalized.filter(\.isDirectory).map { $0.url.standardized.path }
        func wasRemoved(_ item: FileSystemItem) -> Bool {
            let path = item.url.standardized.path
            return removed.contains(item.id) || removedDirectoryPaths.contains(where: { path.hasPrefix($0 + "/") })
        }
        var directories = old.topDirectories
        var contents = old.directoryContents
        for item in normalized {
            var ancestor = item.url.deletingLastPathComponent().standardized
            while ancestor.path.hasPrefix(old.root.path) {
                if let index = directories.firstIndex(where: { $0.url.standardized.path == ancestor.path }) {
                    directories[index].allocatedSize = max(0, directories[index].allocatedSize - item.allocatedSize)
                    directories[index].logicalSize = max(0, directories[index].logicalSize - item.logicalSize)
                }
                contents[ancestor.path]?.removeAll { removed.contains($0.id) }
                if ancestor.path == old.root.path { break }
                let parent = ancestor.deletingLastPathComponent()
                if parent.path == ancestor.path { break }
                ancestor = parent
            }
            if item.isDirectory {
                contents = contents.filter { key, _ in key != item.url.path && !key.hasPrefix(item.url.path + "/") }
            }
        }
        snapshot = ScanSnapshot(
            root: old.root,
            progress: old.progress,
            topFiles: old.topFiles.filter { !wasRemoved($0) },
            topDirectories: directories.filter { !wasRemoved($0) }.sorted { $0.allocatedSize > $1.allocatedSize },
            directoryContents: contents.mapValues { $0.filter { !wasRemoved($0) } },
            issues: old.issues,
            completedAt: old.completedAt,
            scanID: old.scanID,
            volumeID: old.volumeID,
            indexVersion: old.indexVersion,
            categoryReport: CategoryReport(
                summaries: old.categoryReport.summaries,
                identifiedLogicalBytes: old.categoryReport.identifiedLogicalBytes,
                identifiedAllocatedBytes: old.categoryReport.identifiedAllocatedBytes,
                permissionErrors: old.categoryReport.permissionErrors,
                isComplete: false,
                generatedAt: Date()
            )
        )
        if let currentDirectory {
            let currentPath = currentDirectory.standardized.path
            if removedDirectoryPaths.contains(where: { currentPath == $0 || currentPath.hasPrefix($0 + "/") }) {
                self.currentDirectory = old.root
            }
        }
    }

    func navigate(to url: URL?) {
        if sidebar == .explorer, let url {
            loadExplorerDirectory(url)
        } else {
            currentDirectory = url
            selectedIDs.removeAll()
        }
    }

    func openCategory(_ category: ItemCategory) {
        guard let report = displayedCategoryReport else {
            alertMessage = "Une analyse est nécessaire pour afficher les principaux fichiers de cette catégorie."
            return
        }
        let generation = UUID(); categoryNavigationGeneration = generation
        let volumeID = selectedVolumeID, indexGeneration = scanGeneration, origin = sidebar
        DispatchQueue.main.async { [weak self] in
            guard let self, generation == categoryNavigationGeneration,
                  volumeID == selectedVolumeID, indexGeneration == scanGeneration, sidebar == origin else { return }
            LocalDiagnostics.shared.record(action: "ouvrir une catégorie", detail: category.rawValue)
            browseTask?.cancel(); browseGeneration = UUID()
            bubbleTask?.cancel(); bubbleGeneration = UUID(); loaderTask?.cancel()
            explorerPendingDirectory = nil; bubbleIsLoading = false; explorerLoaderVisible = false
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) {
                choosingExplorerStorage = false; resetExplorerTemporaryList()
                // Install the category target before SwiftUI mounts the explorer;
                // its initial task must never mistake this for an empty root view.
                presentCategoryReport(report, category: category, volumeID: volumeID)
                sidebar = .explorer
                resetSectionFilters(); sort = .allocated; categoryFilter = category
                explorerScrollPosition = .nan
            }
        }
    }

    func refreshCategoryExplorer() {
        guard let context = explorerCategoryContext,
              let report = displayedCategoryReport else { return }
        presentCategoryReport(report, category: context.category, volumeID: selectedVolumeID)
    }

    func exploreCategoryAtRoot() {
        guard let context = explorerCategoryContext, let volume = selectedVolume else { return }
        let category = context.category
        explorerCategoryContext = nil
        categoryFilter = category
        loadExplorerDirectory(volume.url)
    }

    private func presentCategoryReport(_ report: CategoryReport, category: ItemCategory, volumeID: String) {
        guard volumeID == selectedVolumeID else { return }
        let summary = report.summary(for: category)
        let items = knownCategoryItems(summary: summary, volumeID: volumeID)
        currentDirectory = nil
        selectedIDs.removeAll()
        explorerItems = items
        explorerIssues = []
        explorerIsLoading = false
        explorerShowsSmallItems = false
        explorerCategoryContext = ExplorerCategoryContext(
            category: category,
            totalLogicalBytes: summary.logicalBytes,
            totalAllocatedBytes: summary.allocatedBytes,
            totalFileCount: summary.fileCount,
            knownItemCount: items.count,
            knownAllocatedBytes: items.reduce(0) { $0 + $1.allocatedSize },
            reportIsComplete: report.isComplete,
            generatedAt: report.generatedAt
        )
    }

    private func knownCategoryItems(summary: CategorySummary, volumeID: String) -> [FileSystemItem] {
        var candidates = summary.topContributors
        if let snapshot, snapshot.volumeID == volumeID {
            candidates.append(contentsOf: snapshot.topFiles)
        }
        if let liveSummary, liveSummary.volumeID == volumeID {
            candidates.append(contentsOf: liveSummary.rootItems)
        }

        var byPath: [String: FileSystemItem] = [:]
        for item in candidates where !item.isDirectory && item.category == summary.category {
            let path = item.url.standardizedFileURL.path
            if let existing = byPath[path], existing.allocatedSize >= item.allocatedSize { continue }
            byPath[path] = item
        }
        return Array(byPath.values.sorted {
            if $0.allocatedSize != $1.allocatedSize { return $0.allocatedSize > $1.allocatedSize }
            return $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending
        }.prefix(500))
    }

    func examineCleanupItem(_ item: FileSystemItem) {
        if item.isDirectory {
            sidebar = .explorer
            selectedIDs.removeAll()
            Task { @MainActor [weak self] in
                await Task.yield()
                self?.loadExplorerDirectory(item.url)
            }
        } else {
            reveal(item)
        }
    }

    func quickLookSelection() {
        guard let item = selectedItems.first, !item.isDirectory else { return }
        QuickLookPresenter.shared.present(item.url)
    }
}

@MainActor
private final class QuickLookPresenter: NSObject, @preconcurrency QLPreviewPanelDataSource {
    static let shared = QuickLookPresenter()
    private var url: URL?

    func present(_ url: URL) {
        self.url = url
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { url == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> any QLPreviewItem { url! as NSURL }
}


extension AppModel {
    func ensureBubbleAnalysis() {
        if isPreviewMode { return }
        guard explorerPendingDirectory == nil, !choosingExplorerStorage, explorerShowsGraph, sidebar == .explorer,
              let volume = selectedVolume else { return }
        let directory = currentDirectory ?? volume.url
        if let store = directoryIndexStore, store.volumeID == volume.id, store.root == volume.url.standardizedFileURL {
            loadBubbleFrame(directory, store: store); return
        }
        bubbleTask?.cancel()
        let generation = UUID(); bubbleGeneration = generation; bubbleIsLoading = true
        bubbleTask = Task { [weak self] in
            guard let self else { return }
            do {
                let store = try await Task.detached(priority: .userInitiated) { try DirectoryIndexStore(volumeID: volume.id, root: volume.url) }.value
                guard !Task.isCancelled, bubbleGeneration == generation, selectedVolumeID == volume.id,
                      currentDirectory == directory || currentDirectory == nil else { return }
                directoryIndexStore = store; loadBubbleFrame(directory, store: store)
            } catch {
                if bubbleGeneration == generation { bubbleIsLoading = false; bubbleMessage = "Graphique indisponible. La liste reste accessible." }
                LocalDiagnostics.shared.record(action: "préparation de l’explorateur", error: error)
            }
        }
    }

    private func loadBubbleFrame(_ directory: URL, store: DirectoryIndexStore) {
        guard store.volumeID == selectedVolumeID else { return }
        bubbleTask?.cancel()
        let generation = UUID(); bubbleGeneration = generation
        let volumeID = selectedVolumeID
        let items = explorerPendingDirectory != nil ? nil : explorerItems
        let maximum = maximumBubbles
        let diameter = bubbleAvailableDiameter
        bubbleIsLoading = true
        bubbleTask = Task { [weak self] in
            guard let self else { return }
            defer { if bubbleGeneration == generation { bubbleIsLoading = false } }
            do {
                let partial = scanNeedsRefresh || isScanning || snapshot?.completedAt == nil || (snapshot?.progress.permissionErrors ?? 0) > 0
                let frame = try await store.bubbleFrame(forPath: directory.path, partial: partial, items: items, maximumVisible: maximum, availableDiameter: diameter)
                guard !Task.isCancelled, bubbleGeneration == generation, selectedVolumeID == volumeID, currentDirectory?.path == directory.path else { return }
                bubbleFrame = frame
                if frame.totalBytes == nil {
                    bubbleMessage = isScanning ? "Analyse du disque… Les tailles se précisent en arrière-plan." : "Tailles des dossiers inconnues. Analysez le disque pour compléter le graphique."
                    await analyzeUnindexedVolumeIfNeeded(volumeID)
                } else { bubbleMessage = (frame.isPartial ? "Analyse partielle" : "Tailles mesurées") + " · Dossiers et fichiers de ce niveau" }
            } catch is CancellationError { }
            catch { LocalDiagnostics.shared.record(action: "graphique de l’explorateur", error: error); if bubbleGeneration == generation { bubbleFrame = nil; bubbleMessage = "Graphique indisponible. La liste reste accessible." } }
        }
    }

    func resizeBubbleLayout(width: Double, height: Double) {
        let maximum = min(24, max(4, Int(max(200, width) * max(200, height) / 18000)))
        let diameter = max(100, min(width, height) - 12)
        guard maximum != maximumBubbles || abs(diameter - bubbleAvailableDiameter) > 20 else { return }
        bubbleAvailableDiameter = diameter
        maximumBubbles = maximum
        if let directory = currentDirectory, let store = directoryIndexStore { loadBubbleFrame(directory, store: store) }
    }

    func cancelExplorerLoading() {
        browseTask?.cancel(); bubbleTask?.cancel(); browseGeneration = UUID(); bubbleGeneration = UUID()
        loaderTask?.cancel(); explorerLoaderVisible = false; explorerPendingDirectory = nil
        if isScanning { stopScan() }
        if let volume = selectedVolume { autoScanAttempts.insert(volume.id) }
        explorerIsLoading = false; bubbleIsLoading = false
        bubbleMessage = "Chargement annulé. Ouvrez un dossier ou relancez l’analyse pour reprendre."
    }

    var canBrowseBack: Bool { explorerPendingDirectory != nil || explorerHistoryPosition > 0 }
    var canBrowseForward: Bool { explorerHistory.indices.contains(explorerHistoryPosition + 1) }

    func browseHistory(_ direction: Int) {
        if explorerPendingDirectory != nil && direction < 0 { cancelExplorerLoading(); return }
        navigationBack = direction < 0
        let next = explorerHistoryPosition + direction
        guard explorerHistory.indices.contains(next) else { return }
        explorerHistoryPosition = next; navigatingHistory = true
        loadExplorerDirectory(explorerHistory[next]); navigatingHistory = false
    }

    func openBubble(_ node: FolderBubble) {
        if node.isAggregate {
            let known = explorerItems.filter { $0.hasKnownSize && $0.allocatedSize > 0 && !$0.isSymbolicLink }.sorted { $0.allocatedSize == $1.allocatedSize ? $0.id < $1.id : $0.allocatedSize > $1.allocatedSize }
            bubbleRemainderPaths = Set(known.dropFirst(node.skipCount).map(\.id))
            explorerTemporaryList = true; resetSectionFilters()
        } else if node.isDirectory { navigationAnchor = UnitPoint(x: min(1, max(0, (node.circle.x + 1) / 2)), y: min(1, max(0, (node.circle.y + 1) / 2))); loadExplorerDirectory(URL(fileURLWithPath: node.path)) }
        else { selectedIDs = [node.path]; explorerHoveredID = node.path }
    }

    func showDirectFiles() {
        explorerTemporaryList = true; bubbleRemainderPaths = nil
        resetSectionFilters(); kindFilter = .files
    }

    func resetSectionFilters() {
        searchText = ""; sizeFilter = .all; categoryFilter = nil; kindFilter = .all; sort = .allocated
        if sidebar == .applications { applicationProtectionFilter = 0 }
    }

    var selectedCleanupItems: [FileSystemItem] {
        SelectionNormalizer.normalize((displayedCleanupReport?.suggestions.flatMap(\.items) ?? []).filter { cleanupSelectedIDs.contains($0.id) })
    }

    func selectRecognizedTemporaries() {
        guard !operationsAreBusy else { cleanupActionMessage = "Terminez ou annulez l’opération en cours."; return }
        guard let report = displayedCleanupReport else { cleanupActionMessage = "Calcul du nettoyage conseillé…"; calculateCleanup(); return }
        resetSectionFilters()
        let allowed: Set<CleanupSuggestionKind> = [.xcodeDerivedData, .toolCaches, .applicationCaches, .diagnosticReports]
        let items = report.suggestions.filter { allowed.contains($0.id) && $0.confidence == .high && $0.action == .reviewAndTrash }.flatMap(\.items).filter(\.isTrashable)
        cleanupSelectedIDs = Set(SelectionNormalizer.normalize(items).map(\.id))
        cleanupActionMessage = items.isEmpty ? "Aucun temporaire reconnu admissible. Les documents et sauvegardes restent conservés." : "\(cleanupSelectedIDs.count) élément(s) sélectionné(s). Examinez la sélection avant de nettoyer. Les filtres ont été réinitialisés."
    }

    func chooseDuplicateDirectory() {
        guard !operationsAreBusy else { duplicateError = "Terminez ou annulez l’opération en cours."; return }
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        panel.message = "Choisissez un dossier personnel. Les contenus seront comparés ; aucun fichier ne sera supprimé."
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        startDuplicateAnalysis(directory: directory)
    }

    var trashSummaryLabel: String {
        guard let summary = trashSummary else { return trashSummaryIsLoading ? "Corbeille · Calcul en cours" : "Corbeille · Indisponible" }
        if summary.items.isEmpty && summary.requiresAccess { return "Corbeille · Accès requis" }
        if !summary.hasMeasuredSize { return "Corbeille · Taille indisponible" }
        return "Corbeille · " + (summary.isPartial ? "≥ " : "") + ByteCountFormatter.storage.string(fromByteCount: summary.totalAllocatedBytesUpperBound)
    }

    func refreshTrashSummary(force: Bool = false) {
        if isPreviewMode { return }
        if trashRefreshTask != nil { if force { trashNeedsRefresh = true }; return }
        guard force || Date().timeIntervalSince(trashCheckedAt) >= 30 else { return }
        trashSummaryIsLoading = true
        trashRefreshTask = Task { [weak self] in
            guard let self else { return }
            trashSummary = await trashService.inventoryTrash(volumes: volumes)
            if showingEmptyTrash, emptyTrashStep == .inventory || emptyTrashStep == .confirmation {
                trashInventory = trashSummary
                trashInventoryIsLoading = false
            }
            trashCheckedAt = Date()
            trashSummaryIsLoading = false
            trashRefreshTask = nil
            if trashNeedsRefresh { trashNeedsRefresh = false; refreshTrashSummary(force: true) }
        }
    }
}
