import AppKit
import StorageCore
import SwiftUI

struct ContentView: View {
    @State private var sidebarVisible = true
    @State private var compactWindow = false
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var updates: SoftwareUpdates

    private var detailTitle: String {
        let section = model.sidebar?.rawValue ?? "Stockage"
        guard let volume = model.selectedVolume else { return section }
        return "\(section) — \(volume.name)"
    }

    private let sections: [SidebarSection] = [.applications, .overview, .explorer, .categories, .cleanup]

    private var sidebarNavigation: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(sections) { section in
                let selected = model.sidebar == section
                Button {
                    let previous = model.sidebar
                    model.sidebar = section
                    if section == .explorer, previous != .explorer, !model.isPreviewMode { model.enterExplorer() }
                    if compactWindow { sidebarVisible = false }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: section.icon).font(.system(size: 16, weight: .medium))
                            .frame(width: 21).accessibilityHidden(true)
                        Text(section.rawValue).font(.system(size: 13, weight: selected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(selected ? AppTheme.emphasis(colorScheme) : Color.primary)
                    .frame(maxWidth: .infinity, minHeight: 41, alignment: .leading)
                    .padding(.horizontal, 12).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(selected ? AppTheme.selection(colorScheme) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                .animation(MotionTokens.enabled ? .easeOut(duration: MotionTokens.section) : nil, value: selected)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 8)
            if let volume = model.selectedVolume { SidebarDisk(volume: volume) }
            Label("Analyse locale", systemImage: "lock.shield")
                .font(.system(size: 12)).foregroundStyle(.secondary).padding(.leading, 12).padding(.top, 10)
        }
        .padding(.horizontal, 12).padding(.vertical, 19).frame(width: 216)
        .background(AppTheme.sidebar(colorScheme))
    }

    private var commandBar: some View {
        HStack(spacing: 10) {
            Button("Afficher ou masquer la navigation", systemImage: "sidebar.left") { sidebarVisible.toggle() }
                .labelStyle(.iconOnly).buttonStyle(WorkspaceButton(plain: true, compact: true))
                .keyboardShortcut("s", modifiers: [.control, .command])
                .help("Afficher ou masquer la navigation")
            BriocheLogo().frame(width: 36, height: 36).workspaceSurface(9).accessibilityHidden(true)
            Text("StorageScope").font(.system(size: 17, weight: .bold)).fixedSize()
            if !compactWindow {
                Text("v" + AppIdentity.version).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    .fixedSize()
            }
            Button { updates.activate() } label: {
                if let version = updates.availableVersion, !updates.installing, !compactWindow {
                    Label("Mise à jour \(version)", systemImage: updates.symbol).fontWeight(.semibold)
                } else {
                    Image(systemName: updates.symbol)
                        .foregroundStyle(updates.availableVersion == nil ? Color.secondary : AppTheme.emphasis(colorScheme))
                }
            }
            .buttonStyle(WorkspaceButton(plain: updates.availableVersion == nil, compact: true))
            .foregroundStyle(.secondary).help(updates.status).accessibilityLabel(updates.status)
            .disabled(updates.checking || updates.installing || (updates.availableVersion != nil && model.operationsAreBusy))
            if updates.installing {
                ProgressView(value: updates.progress).frame(width: 60)
                if updates.canCancel { Button("Annuler") { updates.cancel() } }
            }
            Spacer(minLength: 0)
            if !updates.installing || !compactWindow {
                volumeMenu
            }
            Button { model.prepareEmptyTrash() } label: {
                if compactWindow { Image(systemName: "trash") }
                else { Label(model.trashSummaryLabel, systemImage: "trash") }
            }
            .buttonStyle(WorkspaceButton()).accessibilityLabel(model.trashSummaryLabel)
            .help(model.trashSummaryLabel + " · Consulter la Corbeille du compte actuel")
            if model.isScanning {
                Button("Arrêter", systemImage: "stop.fill") { model.stopScan() }
                    .buttonStyle(WorkspaceButton(prominent: true))
            } else {
                Button("Analyser le disque", systemImage: "play.fill") { model.startScan() }
                    .buttonStyle(WorkspaceButton(prominent: true))
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(model.selectedVolume == nil || model.operationsAreBusy)
            }
        }
        .padding(.horizontal, 18).frame(height: 62).background(AppTheme.surface(colorScheme))
    }

    private var volumeMenu: some View {
        Menu {
            Picker("Volume", selection: Binding(
                get: { model.selectedVolumeID },
                set: { model.selectVolume(id: $0) }
            )) {
                ForEach(model.volumes) { Text($0.name).tag($0.id) }
            }.pickerStyle(.inline)
        } label: {
            Label(model.selectedVolume?.name ?? "Choisir un disque", systemImage: "internaldrive")
                .labelStyle(.titleAndIcon).lineLimit(1).truncationMode(.middle)
        }
        .menuStyle(.button).buttonStyle(WorkspaceButton(menu: true)).menuIndicator(.hidden)
        .frame(maxWidth: compactWindow ? 160 : 210, alignment: .trailing)
        .disabled(model.operationsAreBusy && !model.isScanning)
        .help(model.selectedVolume?.url.path ?? "Choisir un disque")
    }

    var body: some View {
        VStack(spacing: 0) {
            commandBar
            Rectangle().fill(AppTheme.line(colorScheme)).frame(height: 1)
            if updates.showsOffer, let version = updates.availableVersion {
                VStack(alignment: .leading, spacing: 8) {
                    Label("StorageScope \(version) est disponible", systemImage: "arrow.down.circle.fill")
                        .font(.headline)
                    Text(updates.offerDetail).font(.callout).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Mettre à jour et redémarrer") { updates.activate() }
                            .buttonStyle(.borderedProminent).disabled(!updates.canInstallOffer)
                            .accessibilityIdentifier("install-available-update")
                        Button("Plus tard") { updates.dismissOffer() }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                .background(AppTheme.accent.opacity(colorScheme == .dark ? 0.18 : 0.08))
                .overlay(alignment: .leading) { Rectangle().fill(AppTheme.accent).frame(width: 4) }
                .accessibilityElement(children: .contain).accessibilityIdentifier("available-update-banner")
            }
            HStack(spacing: 0) {
                if sidebarVisible && !compactWindow {
                    sidebarNavigation
                    Rectangle().fill(AppTheme.line(colorScheme)).frame(width: 1)
                }
                sectionContent.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(alignment: .leading) {
                if sidebarVisible && compactWindow {
                    Color.black.opacity(0.18).onTapGesture { sidebarVisible = false }.accessibilityHidden(true)
                    sidebarNavigation.shadow(color: .black.opacity(0.12), radius: 8, x: 3)
                        .onExitCommand { sidebarVisible = false }
                }
            }
        }
        .background(WindowLayoutObserver { compact in
            guard compact != compactWindow else { return }
            compactWindow = compact
            sidebarVisible = !compact
        })
        .task { model.refreshTrashSummary(force: true) }
        .environmentObject(model.inventory)
        .environmentObject(model.explorer)
        .environmentObject(model.guided)
        .accentColor(AppTheme.accent)
        .background(AppTheme.canvas(colorScheme))
        .buttonStyle(SoftButtonStyle())
        .toolbar { toolbar }
        .navigationTitle(detailTitle)
        .onChange(of: model.sidebar) { _, section in
            guard section == model.sidebar else { return }
            if section != .explorer { model.navigate(to: nil) }
            if section == .applications { model.loadApplications() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.refreshVolumes(); model.refreshTrashSummary(force: model.showingEmptyTrash || model.trashSummary?.requiresAccess == true) }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            model.refreshVolumes()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            model.refreshVolumes()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didRenameVolumeNotification)) { _ in
            model.refreshVolumes()
        }
        .alert("Mettre à la corbeille ?", isPresented: $model.showingTrashConfirmation) {
            Button("Annuler", role: .cancel) {}
            Button("Mettre à la corbeille", role: .destructive) { model.confirmTrash() }
        } message: {
            Text(model.trashConfirmationMessage)
        }
        .alert("StorageScope", isPresented: Binding(get: { model.alertMessage != nil }, set: { if !$0 { model.alertMessage = nil } })) {
            Button("OK") { model.alertMessage = nil }
        } message: { Text(model.alertMessage ?? "") }
        .sheet(isPresented: $model.showingAccessIssues) {
            if let snapshot = model.snapshot {
                AccessIssuesView(snapshot: snapshot)
                    .frame(minWidth: 780, minHeight: 520)
            }
        }
        .sheet(isPresented: $model.showingEmptyTrash) {
            EmptyTrashView()
                .environmentObject(model)
                .frame(minWidth: 680, minHeight: 500)
        }
        .sheet(isPresented: $model.showingUninstall) {
            UninstallView()
                .environmentObject(model)
                .environmentObject(model.inventory)
                .frame(minWidth: 660, minHeight: 560)
        }
    }

    private var sectionContent: some View {
        Group {
            if model.sidebar == .volumes {
                VolumesView()
            } else if model.sidebar == .explorer {
                if model.choosingExplorerStorage { ExplorerStorageChooser() }
                else { StorageExplorerView() }
            } else if model.sidebar == .applications {
                ApplicationsView()
            } else if model.sidebar == .cleanup {
                EnhancedCleanupView()
            } else if model.sidebar == .categories {
                EnhancedCategoriesView()
            } else {
                StorageResultsView()
            }
        }
        .softTransition(model.sidebar?.rawValue ?? "", duration: MotionTokens.section, zoom: false)
    }

    private func openLocalFolder(_ name: String) {
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/StorageScope/" + name, isDirectory: true)
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true); NSWorkspace.shared.open(directory) }
        catch { model.alertMessage = error.localizedDescription }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Label(model.indexFreshness.rawValue, systemImage: model.indexFreshness == .current ? "checkmark.circle.fill" : model.indexFreshness == .checking || model.indexFreshness == .updating ? "arrow.triangle.2.circlepath" : "exclamationmark.circle")
                .labelStyle(.titleAndIcon).fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(model.indexFreshness == .current ? Color.green : Color.secondary)
                .font(.caption).help(model.indexStatusHelp).accessibilityLabel(model.indexFreshness.rawValue + ". " + model.indexStatusMessage)
            .disabled(model.operationsAreBusy && !model.isScanning)

            Menu("Plus", systemImage: "ellipsis.circle") {
                Button("Rechercher des mises à jour…") { updates.check() }.disabled(model.operationsAreBusy)
                Button("Historique local") { openLocalFolder("History") }
                Button("Ouvrir les diagnostics") { openLocalFolder("Diagnostics") }
                Button("Exporter les diagnostics…") { DiagnosticLifecycle.export() }
                Divider()
                Menu("Autres vues") {
                    ForEach([SidebarSection.largestFiles, .largestFolders, .volumes, .lastScan]) { section in
                        Button(section.rawValue) { model.sidebar = section }
                    }
                }
            }
        }
    }
}

private struct ExplorerStorageChooser: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                WorkspaceHeading(title: "Choisir un stockage", subtitle: model.storageChoiceMessage)
                Button("Actualiser", systemImage: "arrow.clockwise") { model.refreshVolumes() }
                    .buttonStyle(WorkspaceButton())
            }
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(model.volumes.filter(\.isLocal)) { volume in
                        Button { model.openExplorerStorage(id: volume.id) } label: {
                            HStack(spacing: 16) {
                                Image(systemName: volume.isInternal ? "internaldrive" : "externaldrive")
                                    .font(.system(size: 23)).foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 7) {
                                    HStack {
                                        Text(volume.name).font(.system(size: 15, weight: .semibold))
                                        Text(volume.url.path).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    }
                                    if volume.statisticsAvailable && volume.capacity > 0 {
                                        CapacityBar(ratio: Double(volume.used) / Double(volume.capacity))
                                        Text("\(StorageAmount.label(volume.available)) libres sur \(StorageAmount.label(volume.capacity))")
                                            .font(.system(size: 12)).foregroundStyle(.secondary)
                                    } else {
                                        Text("Capacité et espace libre indisponibles").foregroundStyle(.secondary)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }.padding(18).workspaceSurface().contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(model.operationsAreBusy && !model.isScanning)
                    }
                }
            }
        }.padding(22)
    }
}

private struct StorageResultsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var detailedItem: FileSystemItem?

    var body: some View {
        GeometryReader { area in
            results(inlineDetails: area.size.width >= 838 && area.size.height >= 585, height: area.size.height)
        }
        .sheet(item: $detailedItem) { item in
            VStack(spacing: 0) {
                ItemDetailView(item: item)
                HStack {
                    Spacer()
                    Button("Fermer") { detailedItem = nil }.keyboardShortcut(.cancelAction)
                }.padding(14)
            }.frame(width: 430, height: 440)
        }
    }

    private func results(inlineDetails: Bool, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkspaceHeading(title: model.sidebar?.rawValue ?? "Vue d’ensemble", subtitle: volumeSummary,
                             search: model.snapshot == nil ? nil : "Rechercher un élément")
            if model.isScanning {
                ScanProgressView(status: model.scanStatus).padding(.top, 12).workspaceSurface()
            } else if model.sidebar == .overview, let volume = model.selectedVolume, model.snapshot == nil || height >= 420 {
                let report = model.displayedCategoryReport
                let condensed = report?.summaries.isEmpty == false && height < 585
                VStack(spacing: 0) {
                    if !condensed {
                        VolumeCard(
                            volume: volume,
                            progress: model.snapshot?.progress,
                            recoverableTrashBytes: model.recoverableTrashBytes
                        )
                    }
                    if let report, !report.summaries.isEmpty {
                        if !condensed { Divider().padding(.horizontal, 16) }
                        CategoryOverview(report: report)
                    }
                }.workspaceSurface()
            }
            if let snapshot = model.snapshot {
                if snapshot.progress.permissionErrors > 0 {
                    PermissionBanner(snapshot: snapshot) { model.showingAccessIssues = true }
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                }
                breadcrumb(snapshot: snapshot)
                HStack {
                    ResultFilters(showsCategory: true)
                    Spacer(minLength: 0)
                    if model.sidebar == .overview, model.displayedCategoryReport != nil {
                        Button("Toutes les catégories") { model.sidebar = .categories }.buttonStyle(.link)
                    }
                }
                HStack(spacing: 0) {
                    ItemTable(items: model.visibleItems)
                    if inlineDetails, model.selectedItems.count == 1, let selected = model.selectedItems.first {
                        Divider()
                        ItemDetailView(item: selected).frame(width: 248)
                    }
                }.workspaceSurface()
                selectionBar(inlineDetails: inlineDetails)
            } else if model.isScanning {
                ContentUnavailableView("Préparation de l’index…", systemImage: "externaldrive.badge.timemachine", description: Text("Les premiers résultats apparaîtront après environ 1 000 éléments."))
            } else {
                ContentUnavailableView {
                    Label("Repérez les fichiers volumineux", systemImage: "internaldrive")
                } description: {
                    Text("L’analyse mesure l’espace occupé par vos fichiers sur ce disque. Elle reste sur cet appareil.")
                } actions: {
                    Button("Analyser le disque") { model.startScan() }.buttonStyle(WorkspaceButton(prominent: true))
                        .disabled(model.selectedVolume == nil || model.operationsAreBusy)
                }.workspaceSurface()
            }
        }.padding(.horizontal, 22).padding(.top, 21).padding(.bottom, 16)
    }

    private var volumeSummary: String {
        guard let volume = model.selectedVolume else { return "Choisissez un disque" }
        guard volume.statisticsAvailable else { return volume.name }
        return "\(volume.name) · \(StorageAmount.label(volume.available)) libres sur \(StorageAmount.label(volume.capacity))"
    }

    @ViewBuilder private func breadcrumb(snapshot: ScanSnapshot) -> some View {
        if let current = model.currentDirectory {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    Button(model.selectedVolume?.name ?? (snapshot.root.lastPathComponent.isEmpty ? "Volume" : snapshot.root.lastPathComponent)) { model.navigate(to: snapshot.root) }
                    let components = pathComponents(from: snapshot.root, to: current)
                    ForEach(Array(components.enumerated()), id: \.offset) { index, component in
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        Button(component) {
                            let target = components.prefix(index + 1).reduce(snapshot.root) { $0.appendingPathComponent($1, isDirectory: true) }
                            model.navigate(to: target)
                        }
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 18).padding(.vertical, 8)
            }
            Divider()
        }
    }

    private func pathComponents(from root: URL, to url: URL) -> [String] {
        let rootParts = root.standardizedFileURL.pathComponents
        let all = url.standardizedFileURL.pathComponents
        return Array(all.dropFirst(min(rootParts.count, all.count)))
    }

    @ViewBuilder private func selectionBar(inlineDetails: Bool) -> some View {
        let selection = model.selectedItems
        if !selection.isEmpty {
            HStack(spacing: 10) {
                let count = selection.count == 1 ? "1 élément sélectionné" : "\(selection.count.formatted()) éléments sélectionnés"
                Text(count + " · " + StorageAmount.label(model.selectedBytes))
                    .font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer()
                if !inlineDetails, selection.count == 1 {
                    Button("Détails", systemImage: "info.circle") { detailedItem = selection.first }
                        .buttonStyle(WorkspaceButton())
                }
                Button("Mettre à la Corbeille…", role: .destructive) { model.requestTrashSelection() }
                    .buttonStyle(WorkspaceButton())
                    .disabled(model.operationsAreBusy || selection.contains { !$0.canRequestTrash })
            }
        }
    }
}

private struct VolumeCard: View {
    let volume: StorageVolume
    var progress: ScanProgress? = nil
    var recoverableTrashBytes: Int64 = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(volume.name, systemImage: "internaldrive").font(.system(size: 15, weight: .semibold))
                Spacer()
                if volume.statisticsAvailable {
                    Text("\(StorageAmount.label(volume.used)) utilisés sur \(StorageAmount.label(volume.capacity))")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if volume.statisticsAvailable && volume.capacity > 0 {
                CapacityBar(ratio: Double(volume.used) / Double(volume.capacity), height: 8)
            }
            HStack {
                if let progress, volume.statisticsAvailable {
                    Text("Système et espace non attribué · \(StorageAmount.label(max(0, volume.used - progress.allocatedBytesDiscovered)))")
                        .help("Comprend les snapshots et les zones inaccessibles")
                } else {
                    Text(volume.statisticsAvailable ? "\(StorageAmount.label(volume.available)) libres" : "Capacité indisponible")
                }
                Spacer()
                if recoverableTrashBytes > 0 {
                    Label("\(StorageAmount.label(recoverableTrashBytes)) dans la Corbeille", systemImage: "trash")
                        .help("Espace récupérable après vidage de la Corbeille")
                } else if let progress {
                    Text("\(progress.filesScanned.formatted()) fichiers · \(progress.directoriesScanned.formatted()) dossiers")
                }
            }.font(.system(size: 12)).foregroundStyle(.secondary)
        }.padding(.horizontal, 16).padding(.vertical, 13)
    }
}

struct ScanProgressView: View {
    @ObservedObject var status: ScanStatus
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let progress = status.progress
            let elapsed = max(0.1, context.date.timeIntervalSince(progress.startedAt))
            let itemCount = progress.filesScanned + progress.directoriesScanned
            let rate = Double(itemCount) / elapsed
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(status.isFinalizing ? "Finalisation de l’index…" : "Analyse en cours…").font(.headline)
                    Spacer()
                    Text(Duration.seconds(elapsed).formatted(.time(pattern: .minuteSecond))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if let fraction = status.estimatedFraction {
                    ProgressView(value: fraction)
                    Text("Estimation basée sur la dernière analyse · \(fraction.formatted(.percent.precision(.fractionLength(0))))")
                        .font(.caption2).foregroundStyle(.secondary)
                } else {
                    ProgressView().progressViewStyle(.linear)
                    Text("Première analyse · le nombre total de fichiers est encore inconnu")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                HStack(spacing: 14) {
                    Text("\(progress.filesScanned.formatted()) fichiers")
                    Text("\(progress.directoriesScanned.formatted()) dossiers")
                    Text(StorageAmount.label(progress.allocatedBytesDiscovered) + " identifiés")
                    Text("\(Int(rate).formatted()) éléments/s")
                }.font(.caption).foregroundStyle(.secondary)
                Text(progress.currentPath).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
            }
        }.padding(.horizontal, 18).padding(.bottom, 10)
    }
}

private struct PermissionBanner: View {
    let snapshot: ScanSnapshot
    let showDetails: () -> Void

    private var privacyCount: Int {
        snapshot.issues.lazy.filter { $0.isPermissionError && AccessIssueClassifier.category(for: $0) == .privacy }.count
    }

    var body: some View {
        HStack {
            Image(systemName: privacyCount > 0 ? "lock.trianglebadge.exclamationmark.fill" : "checkmark.shield.fill")
                .foregroundStyle(privacyCount > 0 ? .orange : .secondary)
            if privacyCount > 0 {
                Text("Zones inaccessibles dans vos données · \(privacyCount)")
            } else {
                Text("Zones protégées par macOS et ignorées · \(snapshot.progress.permissionErrors)")
            }
            Spacer()
            Button("Voir les détails", action: showDetails)
            Button("Réglages") { PermissionActions.openFullDiskAccess() }
        }
        .padding(10).background((privacyCount > 0 ? Color.orange : Color.secondary).opacity(0.1))
    }
}

private struct AccessIssuesView: View {
    @Environment(\.dismiss) private var dismiss
    let snapshot: ScanSnapshot

    private var categories: [(AccessIssueCategory, [ScanIssue])] {
        AccessIssueCategory.allCases.compactMap { category in
            let values = snapshot.issues.filter { AccessIssueClassifier.category(for: $0) == category }
            return values.isEmpty ? nil : (category, values)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Couverture de l’analyse", systemImage: "lock.shield")
                        .font(.title2.bold())
                    Spacer()
                    Button("Fermer") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                Text("\(snapshot.progress.permissionErrors) refus d’accès et \(snapshot.progress.skippedItems) élément(s) ignoré(s). L’accès complet au disque ne contourne ni SIP, ni les permissions Unix, ni les zones réservées à root.")
                    .foregroundStyle(.secondary)
                if snapshot.issues.count >= 500 {
                    Text("La liste est limitée aux 500 premiers exemples.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(20)
            Divider()
            List {
                ForEach(categories, id: \.0) { category, issues in
                    Section {
                        ForEach(issues) { issue in
                            AccessIssueRow(issue: issue)
                        }
                    } header: {
                        Text("\(category.rawValue) · \(issues.count)")
                    } footer: {
                        if category == .system {
                            Text("Ces chemins restent généralement inaccessibles sans privilèges root et ne doivent pas être contournés.")
                        } else if category == .privacy {
                            Text("Ces chemins devraient souvent devenir lisibles après activation de l’accès complet et relance de l’application.")
                        }
                    }
                }
            }
        }
    }
}

private struct AccessIssueRow: View {
    let issue: ScanIssue
    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: issue.isPermissionError ? "lock.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(issue.isPermissionError ? .orange : .secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(issue.path).font(.callout.monospaced()).textSelection(.enabled)
                Text(issue.message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer()
            Button("Copier") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(issue.path, forType: .string)
            }
        }
        .padding(.vertical, 3)
    }
}

private struct ItemTable: View {
    let items: [FileSystemItem]
    var body: some View {
        NativeFileTable(items: items, mode: .overview)
            .overlay {
                if items.isEmpty { ContentUnavailableView("Aucun élément", systemImage: "magnifyingglass", description: Text("Modifiez la recherche ou les filtres.")) }
            }
    }
}

private struct ItemDetailView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme
    let item: FileSystemItem
    private func field(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).foregroundStyle(.secondary).fixedSize()
            Spacer(minLength: 0)
            Text(value).monospacedDigit().multilineTextAlignment(.trailing)
        }.font(.system(size: 13)).accessibilityElement(children: .combine)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: item.isDirectory ? "folder.fill" : item.category.symbol)
                    .font(.system(size: 35)).foregroundStyle(item.isDirectory ? Color.blue : item.category.tint)
                Text(item.name).font(.system(size: 16, weight: .semibold)).textSelection(.enabled)
                field("Sur disque", item.hasKnownSize ? StorageAmount.label(item.allocatedSize) : "Taille inconnue")
                field("Taille logique", item.hasKnownSize ? StorageAmount.label(item.logicalSize) : "Taille inconnue")
                field("Type", item.category.rawValue)
                field("Risque", DeletionSafetyPolicy.requiresApplicationDataReview(item.url) ? "Données d’application à examiner" : item.safety.rawValue)
                if let modified = item.modificationDate { field("Modification", modified.formatted(date: .numeric, time: .omitted)) }
                Text(item.url.path).font(.system(size: 12)).textSelection(.enabled).foregroundStyle(.secondary)
                Divider()
                Button("Afficher dans le Finder", systemImage: "folder") { model.reveal(item) }.buttonStyle(WorkspaceButton(compact: true))
                Button("Copier le chemin", systemImage: "doc.on.doc") { model.copyPath(item) }.buttonStyle(WorkspaceButton(compact: true))
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }.background(AppTheme.canvas(scheme).opacity(0.5))
    }
}

private struct VolumesView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 330))], spacing: 14) {
                ForEach(model.volumes) { volume in
                    VolumeCard(volume: volume).workspaceSurface()
                        .contentShape(Rectangle())
                        .onTapGesture { model.selectVolume(id: volume.id) }
                        .overlay(alignment: .topTrailing) {
                            if volume.id == model.selectedVolumeID { Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint).padding(26) }
                        }
                }
            }.padding()
        }
    }
}

private struct CleanupSuggestionsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if let report = model.snapshot?.cleanupReport {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Nettoyage conseillé").font(.largeTitle.bold())
                                Text("Jusqu’à \(StorageAmount.label(report.uniquePotentialBytes)) à examiner")
                                    .font(.title3).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if report.permissionErrors > 0 {
                                Label("Couverture partielle", systemImage: "lock.trianglebadge.exclamationmark")
                                    .foregroundStyle(.orange)
                            }
                        }

                        Text("Aucun élément n’est sélectionné ou supprimé automatiquement. Les tailles sont des bornes hautes APFS et l’espace n’est libéré qu’après vidage de la Corbeille.")
                            .padding(12)
                            .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

                        if report.suggestions.isEmpty {
                            ContentUnavailableView("Aucune suggestion évidente", systemImage: "checkmark.circle", description: Text("Le moteur conservateur n’a trouvé aucun candidat fiable parmi ses règles actuelles."))
                        } else {
                            ForEach(report.suggestions) { suggestion in
                                CleanupSuggestionCard(suggestion: suggestion)
                            }
                        }
                    }
                    .padding(24)
                }
            } else if model.isScanning {
                ContentUnavailableView("Suggestions en préparation", systemImage: "sparkles", description: Text("Elles seront publiées après l’agrégation finale, sans ralentir le scan."))
            } else {
                ContentUnavailableView("Analyse requise", systemImage: "sparkles", description: Text("Lance une nouvelle analyse pour obtenir des suggestions basées sur l’ensemble des fichiers parcourus."))
            }
        }
    }
}

private struct CleanupSuggestionCard: View {
    @EnvironmentObject private var model: AppModel
    let suggestion: CleanupSuggestion
    @State private var expanded = false

    private var confidenceColor: Color {
        switch suggestion.confidence {
        case .high: .green
        case .medium: .orange
        case .reviewOnly: .secondary
        }
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(suggestion.title).font(.headline)
                        Text(suggestion.explanation).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Text("jusqu’à " + StorageAmount.label(suggestion.potentialBytes)).font(.headline).monospacedDigit()
                        Text("\(suggestion.itemCount.formatted()) élément(s)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text(suggestion.confidence.rawValue)
                        .font(.caption.bold()).foregroundStyle(confidenceColor)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(confidenceColor.opacity(0.12), in: Capsule())
                    if suggestion.action == .revealOnly {
                        Text("Inspection manuelle").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(expanded ? "Masquer" : "Voir les éléments") { withAnimation { expanded.toggle() } }
                }
                if expanded {
                    Divider()
                    ForEach(suggestion.items) { item in
                        HStack {
                            Image(systemName: item.isDirectory ? "folder.fill" : "doc.fill").foregroundStyle(item.isDirectory ? .blue : .secondary)
                            VStack(alignment: .leading) {
                                Text(item.name).lineLimit(1)
                                Text(item.url.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            Text(StorageAmount.label(item.allocatedSize)).monospacedDigit()
                            Button("Finder") { model.reveal(item) }
                            if item.isDirectory { Button("Explorer") { model.examineCleanupItem(item) } }
                        }
                        .padding(.vertical, 3)
                    }
                    if suggestion.itemCount > suggestion.items.count {
                        Text("Affichage limité aux \(suggestion.items.count) plus gros éléments.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.padding(5)
        }
    }
}

private struct CategoriesView: View {
    @EnvironmentObject private var model: AppModel
    var totals: [(ItemCategory, Int64)] {
        let files = model.snapshot?.topFiles ?? []
        return ItemCategory.allCases.map { category in (category, files.filter { $0.category == category }.reduce(0) { $0 + $1.allocatedSize }) }.sorted { $0.1 > $1.1 }
    }
    var maximum: Int64 { totals.first?.1 ?? 1 }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Pourquoi mon disque est plein ?").font(.largeTitle.bold())
            Text("Répartition des fichiers identifiés dans l’index. Les catégories ne remplacent jamais les tailles mesurées sur le système de fichiers.").foregroundStyle(.secondary)
            ForEach(totals, id: \.0) { category, bytes in
                HStack {
                    Text(category.rawValue).frame(width: 150, alignment: .leading)
                    GeometryReader { proxy in
                        RoundedRectangle(cornerRadius: 4).fill(Color.accentColor.opacity(0.75)).frame(width: max(2, proxy.size.width * CGFloat(Double(bytes) / Double(max(1, maximum)))))
                    }.frame(height: 18)
                    Text(StorageAmount.label(bytes)).monospacedDigit().frame(width: 90, alignment: .trailing)
                }
            }
            Spacer()
        }.padding(28)
    }
}

/// UI copy is in French even if the user's system locale is different.
enum StorageAmount {
    static func label(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file, allowedUnits: [.bytes, .kb, .mb, .gb, .tb], spellsOutZero: false)
            .locale(Locale(identifier: "fr_FR")))
    }
}
