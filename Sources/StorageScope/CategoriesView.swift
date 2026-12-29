import StorageCore
import SwiftUI

struct EnhancedCategoriesView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if let report = model.displayedCategoryReport, !report.summaries.isEmpty {
                let query = model.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                let categories = report.summaries.filter {
                    query.isEmpty || $0.category.rawValue.localizedStandardContains(query)
                    || $0.topContributors.contains { $0.name.localizedStandardContains(query) }
                }.sorted { $0.allocatedBytes > $1.allocatedBytes }
                VStack(alignment: .leading, spacing: 14) {
                    WorkspaceHeading(title: "Catégories", subtitle: categorySummary(report), search: "Rechercher une catégorie")
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            if categories.isEmpty {
                                ContentUnavailableView("Aucune catégorie trouvée", systemImage: "magnifyingglass",
                                                       description: Text("Essayez un autre nom de catégorie ou de fichier."))
                            }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 12)], spacing: 12) {
                                ForEach(categories) { summary in
                                    CategoryCard(summary: summary, total: max(1, report.identifiedAllocatedBytes)) {
                                        model.openCategory(summary.category)
                                    }
                                }
                            }
                            if query.isEmpty, let volume = model.selectedVolume, volume.statisticsAvailable {
                                unidentifiedCard(volume: volume, identified: report.identifiedAllocatedBytes)
                            }
                        }.padding(.trailing, 3).padding(.bottom, 16)
                    }
                }
                .padding(.horizontal, 22).padding(.top, 21)
            } else if model.isScanning {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large)
                    Text("Classification de tous les fichiers…").font(.title2.bold())
                    Text("La grille se remplit au fil de l’analyse.").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("Analyse des catégories requise", systemImage: "square.grid.2x2")
                } description: {
                    Text("Lancez une analyse afin de mesurer tous les fichiers accessibles, pas seulement les plus gros.")
                } actions: {
                    Button("Analyser le volume") { model.startScan() }.buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func categorySummary(_ report: CategoryReport) -> String {
        let status = model.isScanning ? "Analyse en cours" : report.isComplete ? "Analyse complète" : "Analyse partielle"
        return "\(ByteCountFormatter.storage.string(fromByteCount: report.identifiedAllocatedBytes)) identifiés · " + status
    }

    private func unidentifiedCard(volume: StorageVolume, identified: Int64) -> some View {
        let difference = max(0, volume.used - identified)
        return HStack(spacing: 14) {
            Image(systemName: "externaldrive.badge.questionmark").font(.title)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.isScanning ? "Pas encore identifié" : "Système, snapshots et zones non analysées").font(.headline)
                Text("La catégorie Autres regroupe uniquement les fichiers identifiés sans catégorie connue.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(ByteCountFormatter.storage.string(fromByteCount: difference)).font(.title3.bold()).monospacedDigit()
        }
        .padding(16)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
    }
}

struct CategoryCard: View {
    let summary: CategorySummary
    let total: Int64
    let action: () -> Void

    private var fraction: Double { Double(summary.allocatedBytes) / Double(max(1, total)) }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 9) {
                    Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(color)
                        .frame(width: 30, height: 30).background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    Text(summary.category.rawValue).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(ByteCountFormatter.storage.string(fromByteCount: summary.allocatedBytes))
                        .font(.system(size: 20, weight: .bold)).monospacedDigit()
                    Spacer()
                    Text(fraction.formatted(.percent.precision(.fractionLength(fraction < 0.01 ? 1 : 0))))
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                }
                CapacityBar(ratio: fraction, tint: color)
                Text("\(summary.fileCount.formatted()) " + (summary.fileCount == 1 ? "fichier" : "fichiers"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                VStack(spacing: 4) {
                    ForEach(Array(summary.topContributors.sorted { $0.allocatedSize > $1.allocatedSize }.prefix(3))) { contributor in
                        HStack(spacing: 6) {
                            Text(contributor.name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            Text(ByteCountFormatter.storage.string(fromByteCount: contributor.allocatedSize))
                                .monospacedDigit().layoutPriority(1)
                        }.font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }.frame(height: 52, alignment: .top)
            }
            .padding(15)
            .workspaceSurface()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Ouvrir cette catégorie dans l’Explorateur")
    }

    private var color: Color { summary.category.tint }
    private var icon: String { summary.category.symbol }
}
