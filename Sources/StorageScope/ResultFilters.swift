import StorageCore
import SwiftUI

struct ResultFilters: View {
    @EnvironmentObject private var model: AppModel
    var showsKind = true
    var showsCategory = false
    private var filtered: Bool {
        model.sizeFilter != .all || model.kindFilter != .all || model.sort != .allocated
            || model.categoryFilter != nil || !model.searchText.isEmpty
            || (!showsKind && model.applicationProtectionFilter != 0)
    }
    private var hasDetails: Bool { model.kindFilter != .all || (showsCategory && model.categoryFilter != nil) }
    private var protection: String {
        switch model.applicationProtectionFilter {
        case 1: "Désinstallables"
        case 2: "Protégées et services"
        default: "Toutes les apps"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            if !showsKind {
                WorkspaceMenu(title: protection, icon: "square.grid.2x2", active: model.applicationProtectionFilter != 0) {
                    Picker("État", selection: $model.applicationProtectionFilter) {
                        Text("Toutes les apps").tag(0)
                        Text("Désinstallables").tag(1)
                        Text("Protégées et services").tag(2)
                    }.pickerStyle(.inline)
                }
            }
            WorkspaceMenu(title: model.sizeFilter == .all ? "Toutes tailles" : "≥ " + model.sizeFilter.label,
                          icon: "internaldrive", active: model.sizeFilter != .all) {
                Picker("Taille minimale", selection: $model.sizeFilter) {
                    ForEach(SizeFilter.allCases) { Text($0 == .all ? "Toutes tailles" : "Au moins " + $0.label).tag($0) }
                }.pickerStyle(.inline)
            }.help("Taille minimale")
            WorkspaceMenu(title: model.sort.rawValue, icon: "arrow.up.arrow.down", active: model.sort != .allocated) {
                Picker("Tri", selection: $model.sort) {
                    ForEach([ItemSort.allocated, .smallest, .name], id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.inline)
            }.help("Trier les résultats")
            if showsKind {
                WorkspaceMenu(title: hasDetails ? "Filtres actifs" : "Filtres", icon: "line.3.horizontal.decrease",
                              active: hasDetails) {
                    Picker("Afficher", selection: $model.kindFilter) {
                        ForEach(FileKindFilter.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.inline)
                    if showsCategory {
                        Divider()
                        Picker("Catégorie", selection: $model.categoryFilter) {
                            Text("Toutes catégories").tag(ItemCategory?.none)
                            ForEach(ItemCategory.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                        }.pickerStyle(.inline)
                    }
                }
                .help([model.kindFilter.rawValue, model.categoryFilter?.rawValue].compactMap { $0 }.joined(separator: " · "))
            }
            if filtered {
                Button("Réinitialiser les filtres", systemImage: "arrow.counterclockwise") { model.resetSectionFilters() }
                    .labelStyle(.iconOnly).buttonStyle(WorkspaceButton(compact: true)).help("Réinitialiser la recherche, le tri et les filtres")
            }
        }
    }
}
