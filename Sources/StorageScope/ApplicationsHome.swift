import AppKit
import StorageCore
import SwiftUI

struct ApplicationsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var inventory: InventoryPresentation
    @State private var rows: [ApplicationRowPresentation] = []
    @State private var selectedID: String?
    @State private var userSelected = false
    @State private var showDetails = false
    @State private var showGames = false
    @State private var pendingUninstall: InstalledApplication?

    private var selected: ApplicationRowPresentation? { rows.first { $0.id == selectedID } }
    private var queryKey: String { inventory.revision.uuidString + "|" + model.searchText + "|" + model.sort.rawValue + "|\(model.sizeFilter.rawValue)|\(model.applicationProtectionFilter)" }
    private var inventoryCount: String {
        let count = rows.count
        let applications = "\(count.formatted()) application" + (count > 1 ? "s" : "")
        let games = model.managedGames.count
        return games == 0 ? applications : applications + " · \(games.formatted()) " + (games == 1 ? "jeu reconnu" : "jeux reconnus")
    }

    var body: some View {
        GeometryReader { geometry in
            let inspectorVisible = geometry.size.width >= 838
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 9) {
                    WorkspaceHeading(title: "Applications et jeux", subtitle: inventoryCount, search: "Rechercher une application")
                    if model.applicationsAreLoading {
                        ProgressView().controlSize(.small).accessibilityLabel("Actualisation des applications")
                    } else {
                        Button("Actualiser les applications et les jeux", systemImage: "arrow.clockwise") { model.loadApplications() }
                            .labelStyle(.iconOnly).buttonStyle(WorkspaceButton()).help("Actualiser les applications et les jeux")
                    }
                }
                ResultFilters(showsKind: false)
                if !model.managedGames.isEmpty {
                    DisclosureGroup(isExpanded: $showGames) {
                        ScrollView { ManagedGamesPanel() }.frame(maxHeight: min(210, geometry.size.height * 0.32))
                    } label: {
                        Label("Jeux et bibliothèques · \(model.managedGames.count)", systemImage: "gamecontroller.fill").font(.headline)
                    }.padding(10).workspaceSurface(10)
                }
                HStack(spacing: 0) {
                    ZStack {
                        NativeApplicationsTable(rows: rows, icons: inventory.applicationIcons, selection: Binding(
                            get: { selectedID },
                            set: { selectedID = $0; userSelected = $0 != nil }
                        ), model: model)
                        if rows.isEmpty {
                            if model.applicationsAreLoading {
                                VStack(spacing: 14) { ProgressView(); Text("Recherche des applications…").font(.headline); Text("L’inventaire reste disponible hors ligne.").foregroundStyle(.secondary) }
                            } else {
                                ContentUnavailableView("Aucune application à afficher", systemImage: "app.dashed", description: Text(model.applications.isEmpty ? "Actualisez l’inventaire de ce Mac." : "Essayez une autre recherche ou effacez les filtres."))
                            }
                        }
                    }
                    if inspectorVisible, let selected {
                        Divider()
                        ApplicationInspector(row: selected, icon: inventory.applicationIcons[selected.id])
                            .frame(width: min(290, max(246, geometry.size.width * 0.285)))
                            .softTransition(selected.id, zoom: false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .workspaceSurface()
                HStack(spacing: 10) {
                    Label("Documents et sauvegardes conservés par défaut", systemImage: "checkmark.shield")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if !inspectorVisible {
                        Button("Détails", systemImage: "info.circle") { showDetails = true }
                            .buttonStyle(WorkspaceButton()).disabled(selected == nil)
                    }
                    Button("Vérifier la désinstallation…") {
                        if let selected { model.prepareUninstall(selected.application) }
                    }
                    .buttonStyle(WorkspaceButton(prominent: true))
                    .disabled(selected == nil || model.operationsAreBusy)
                }
            }.padding(.horizontal, 22).padding(.top, 21).padding(.bottom, 17)
            .sheet(isPresented: $showDetails, onDismiss: {
                if let application = pendingUninstall { pendingUninstall = nil; model.prepareUninstall(application) }
            }) {
                if let selected {
                    VStack {
                        HStack { Spacer(); Button("Fermer") { showDetails = false }.keyboardShortcut(.cancelAction) }
                        ApplicationInspector(row: selected, icon: inventory.applicationIcons[selected.id])
                        Button("Vérifier la désinstallation…") {
                            pendingUninstall = selected.application; showDetails = false
                        }.buttonStyle(WorkspaceButton(prominent: true)).disabled(model.operationsAreBusy)
                    }.padding(20).frame(width: 430, height: 490)
                }
            }
        }
        .task(id: queryKey) {
            if !model.searchText.isEmpty { try? await Task.sleep(for: .milliseconds(120)); guard !Task.isCancelled else { return } }
            let apps = model.sort == .name ? inventory.applicationsByName : model.sort == .smallest ? inventory.applicationsSmallest : inventory.applicationsLargest
            let sizes = inventory.sizes, query = model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let minimum = model.sizeFilter.rawValue, protection = model.applicationProtectionFilter
            let prepared = await Task.detached(priority: .userInitiated) {
                apps.filter {
                    (minimum == 0 || (sizes[$0.id]?.bytes ?? -1) >= minimum)
                    && (protection == 0 || $0.isProtected == (protection == 2))
                    && (query.isEmpty || ($0.displayName + " " + ($0.bundleIdentifier ?? "")).lowercased().contains(query))
                }.map { ApplicationRowPresentation(application: $0, size: sizes[$0.id] ?? InstallationSize()) }
            }.value
            guard !Task.isCancelled else { return }
            rows = prepared
            // The inventory is re-sorted while measurements arrive. Follow the
            // first usable row until a person deliberately chooses an application.
            if !userSelected || !rows.contains(where: { $0.id == selectedID }) {
                userSelected = false
                selectedID = rows.first(where: { !$0.application.isProtected })?.id ?? rows.first?.id
            }
        }
        .task { if model.applications.isEmpty && !model.applicationsAreLoading { model.loadApplications() } }
    }
}

private struct ApplicationInspector: View {
    let row: ApplicationRowPresentation
    let icon: NSImage?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Image(nsImage: icon ?? NSImage(systemSymbolName: "app.fill", accessibilityDescription: "Application")!)
                    .resizable().scaledToFit().frame(width: 58, height: 58).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(row.application.displayName).font(.system(size: 18, weight: .bold)).textSelection(.enabled)
                    Text(row.application.version.map { "v" + $0 + " · " + row.source } ?? row.source)
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    Text("Espace sur disque").font(.system(size: 12)).foregroundStyle(.secondary)
                    Text(row.diskSpace).font(.system(size: 21, weight: .semibold)).monospacedDigit()
                    if !row.measurement.isEmpty { Text(row.measurement).font(.callout).foregroundStyle(.secondary) }
                }.accessibilityElement(children: .combine)
                VStack(alignment: .leading, spacing: 6) {
                    Label(row.permission, systemImage: row.application.isProtected ? "lock.shield" : "checkmark.circle")
                        .font(.system(size: 13, weight: .semibold))
                    Text(row.application.eligibility.explanation ?? "Les caches seront examinés avant toute action.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Divider()
                VStack(alignment: .leading, spacing: 7) {
                    Text("Emplacement").fontWeight(.semibold)
                    Text(row.application.bundleURL.path).font(.system(size: 12)).foregroundStyle(.secondary)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Button("Afficher dans le Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([row.application.bundleURL])
                    }.buttonStyle(WorkspaceButton(compact: true))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(18)
        }.background(AppTheme.canvas(scheme).opacity(0.5))
    }
}
