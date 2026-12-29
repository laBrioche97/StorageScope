import AppKit
import StorageCore
import SwiftUI

struct EnhancedCleanupView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var guided: GuidedCleanupModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if model.cleanupIsAnalyzing {
                analysisView
            } else if model.displayedCleanupReport != nil || guided.report != nil {
                reportView(model.displayedCleanupReport)
                    .task(id: model.snapshot?.scanID) { guided.analyzeIfNeeded() }
            } else if model.duplicateIsAnalyzing || model.duplicateReport != nil || model.duplicateError != nil {
                ScrollView { DuplicateAnalysisPanel().padding(24) }
            } else if model.isScanning {
                analysisWaitingView
            } else {
                ContentUnavailableView {
                    Label("Nettoyage conseillé", systemImage: "sparkles")
                } description: {
                    Text("L’analyse rapide réutilise l’index du volume et ne lit pas le contenu de vos documents.")
                } actions: {
                    Button("Calculer le nettoyage") { model.calculateCleanup() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                    Button("Rechercher des doublons…") { model.chooseDuplicateDirectory() }
                }
            }
        }
    }

    private var analysisView: some View {
        VStack(spacing: 22) {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
                Image(systemName: "sparkles")
                    .font(.system(size: 58, weight: .medium))
                    .foregroundStyle(.tint)
                    .rotationEffect(.degrees(reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3) * 120))
                    .shadow(color: .accentColor.opacity(0.25), radius: 18)
            }
            Text(model.cleanupProgress?.phase.rawValue ?? "Analyse du nettoyage").font(.largeTitle.bold())
            if let progress = model.cleanupProgress {
                ProgressView(value: progress.fraction).frame(maxWidth: 480)
                Text("\(progress.completedUnits.formatted()) sur \(progress.totalUnits.formatted()) vérifications")
                    .font(.callout).foregroundStyle(.secondary)
                if let path = progress.currentPath {
                    Text(path).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).frame(maxWidth: 620)
                }
            } else {
                ProgressView().progressViewStyle(.linear).frame(maxWidth: 480)
            }
            Button("Annuler") { model.cancelCleanup() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(30)
    }

    private var analysisWaitingView: some View {
        CleanupWaitingView(status: model.scanStatus)
            // Asks for the calculation once; it starts by itself when the scan ends.
            .task { model.calculateCleanup() }
    }

    private var cleanupSummary: String {
        guard let volume = model.selectedVolume, volume.statisticsAvailable else { return "Choisissez les éléments à examiner" }
        return "\(size(volume.available)) libres sur \(size(volume.capacity))"
    }

    private func reportView(_ report: CleanupReport?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                WorkspaceHeading(title: "Nettoyage conseillé", subtitle: cleanupSummary, search: "Rechercher un élément")
                Button("Recalculer", systemImage: "arrow.clockwise") { model.calculateCleanup() }
                    .labelStyle(.iconOnly).buttonStyle(WorkspaceButton()).disabled(model.operationsAreBusy)
                    .help("Recalculer les éléments à nettoyer")
            }
            ResultFilters()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    GuidedCleanupPanel()
                    if let report { recognizedItems(report) }
                    DuplicateAnalysisPanel()
                }.groupBoxStyle(WorkspaceGroupStyle()).padding(.trailing, 3).padding(.bottom, 14)
            }
        }.padding(.horizontal, 22).padding(.top, 21)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            let recognized = model.recognizedSelection
            let selection = GuidedCleanupReport.withoutNested(guided.selectedFindings + recognized)
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(selection.isEmpty ? "Aucun élément choisi" : items(selection.count) + (selection.count > 1 ? " choisis" : " choisi")).font(.headline)
                    Text(selection.isEmpty ? "Cochez ce que vous voulez récupérer. Rien ne part sans une dernière confirmation."
                        : "Jusqu’à \(size(GuidedCleanupReport.bytes(of: selection))) à récupérer")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Vérifier la sélection…") { guided.review(adding: recognized) }
                    .buttonStyle(WorkspaceButton(prominent: true)).disabled(selection.isEmpty || model.operationsAreBusy)
            }.padding(.horizontal, 22).padding(.vertical, 14)
                .background(AppTheme.canvas(scheme)).overlay(alignment: .top) { Rectangle().fill(AppTheme.line(scheme)).frame(height: 1) }
        }
    }

    /// Prudent allowlist rules, below the explained findings.
    @ViewBuilder private func recognizedItems(_ report: CleanupReport) -> some View {
        let suggestions = model.remainingSuggestions
        let visible = suggestions.filter { !model.filteredForDisplay($0.items).isEmpty }
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Caches et fichiers reconnus").font(.title2.bold())
                Spacer()
                if report.permissionErrors > 0 {
                    Label("Couverture partielle", systemImage: "lock.trianglebadge.exclamationmark").foregroundStyle(.orange)
                }
            }
            Text("Repérés par des règles prudentes dans l’analyse du \(report.generatedAt.formatted(date: .abbreviated, time: .shortened)). Les tailles sont des maximums.")
                .font(.callout).foregroundStyle(.secondary)
        }
        HStack {
            Button("Sélectionner les temporaires reconnus") { model.selectRecognizedTemporaries() }.disabled(model.operationsAreBusy)
            Button("Tout décocher") { model.cleanupSelectedIDs.removeAll(); guided.selectedIDs.removeAll() }
        }
        if !model.cleanupActionMessage.isEmpty { Text(model.cleanupActionMessage).font(.callout).foregroundStyle(.secondary) }
        if suggestions.isEmpty {
            Label("Les règles prudentes n’ont rien trouvé d’autre.", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        } else {
            ForEach(visible.sorted { model.sort == .smallest ? $0.potentialBytes < $1.potentialBytes : model.sort == .name ? $0.title.localizedStandardCompare($1.title) == .orderedAscending : $0.potentialBytes > $1.potentialBytes }) { suggestion in
                EnhancedCleanupSuggestionCard(suggestion: suggestion)
            }
            if visible.isEmpty { Text("Aucun élément ne correspond aux filtres. Réinitialisez-les pour retrouver les propositions.").foregroundStyle(.secondary) }
        }
    }
}

private struct EnhancedCleanupSuggestionCard: View {
    @EnvironmentObject private var model: AppModel
    let suggestion: CleanupSuggestion
    @State private var expanded = false

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(suggestion.title, systemImage: (suggestion.items.first?.category ?? .cacheAndLogs).symbol).font(.headline)
                        Text(suggestion.explanation).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text("jusqu’à " + StorageAmount.label(suggestion.potentialBytes)).font(.headline).monospacedDigit()
                        Text("\(suggestion.itemCount.formatted()) élément(s)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text(suggestion.confidence.rawValue).font(.caption.bold()).foregroundStyle(confidenceColor)
                        .padding(.horizontal, 8).padding(.vertical, 3).background(confidenceColor.opacity(0.12), in: Capsule())
                    if suggestion.action == .revealOnly { Text("Inspection uniquement").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button(expanded ? "Masquer" : "Examiner") { withAnimation(.snappy) { expanded.toggle() } }
                }
                if expanded || suggestion.items.contains(where: { model.cleanupSelectedIDs.contains($0.id) }) {
                    Divider()
                    ForEach(model.filteredForDisplay(suggestion.items)) { item in
                        HStack {
                            Toggle("Sélectionner " + item.name, isOn: Binding(get: { model.cleanupSelectedIDs.contains(item.id) }, set: { if $0 { model.cleanupSelectedIDs.insert(item.id) } else { model.cleanupSelectedIDs.remove(item.id) } })).labelsHidden().disabled(suggestion.action != .reviewAndTrash || !item.isTrashable || model.operationsAreBusy)
                            Image(systemName: item.isDirectory ? "folder.fill" : item.category.symbol).foregroundStyle(item.isDirectory ? .blue : .secondary)
                            VStack(alignment: .leading) {
                                Text(item.name).lineLimit(1)
                                Text(item.url.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            Text(StorageAmount.label(item.allocatedSize)).monospacedDigit()
                            Button("Finder") { model.reveal(item) }
                            if item.isDirectory { Button("Explorer") { model.examineCleanupItem(item) } }
                            if suggestion.action == .reviewAndTrash {
                                Button("Corbeille", role: .destructive) { model.requestTrash(items: [item]) }
                            }
                        }
                        .padding(.vertical, 3)
                    }
                    if suggestion.itemCount > suggestion.items.count {
                        Text("Affichage limité aux \(suggestion.items.count) plus gros éléments.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(5)
        }
    }

    private var confidenceColor: Color {
        switch suggestion.confidence {
        case .high: .green
        case .medium: .orange
        case .reviewOnly: .secondary
        }
    }
}

/// Filled once DuplicateAnalysisService is available; kept separate so the expensive
/// content read can never start as a side effect of the fast cleanup.
private struct DuplicateAnalysisPanel: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        GroupBox {
            HStack(spacing: 14) {
                Image(systemName: "doc.on.doc.fill").font(.title).foregroundStyle(.purple)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Analyse approfondie des doublons").font(.headline)
                    Text("Compare à la demande les fichiers non vides par taille, échantillon puis SHA-256. Aucun fichier n’est présélectionné.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Analyser les doublons") { model.chooseDuplicateDirectory() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(7)
            DuplicateResultsInlineView()
        }
    }
}

struct DuplicateResultsInlineView: View {
    @State private var visibleGroupLimit = 30
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if model.duplicateIsAnalyzing {
            VStack(alignment: .leading, spacing: 9) {
                Divider()
                HStack {
                    ProgressView().controlSize(.small)
                    Text(phaseTitle).font(.headline)
                    Spacer()
                    Button("Annuler") { model.cancelDuplicateAnalysis() }
                }
                if let progress = model.duplicateProgress {
                    if progress.totalBytesToHash > 0 {
                        ProgressView(value: min(1, Double(progress.bytesHashed) / Double(progress.totalBytesToHash)))
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    Text("\(progress.filesScanned.formatted()) fichiers examinés · \(progress.candidateFiles.formatted()) candidats · \(progress.groupsFound.formatted()) groupes")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(progress.currentPath).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            .padding(.top, 8)
        } else if let error = model.duplicateError {
            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).padding(.top, 8)
        } else if let report = model.duplicateReport {
            VStack(alignment: .leading, spacing: 12) {
                Divider()
                HStack {
                    VStack(alignment: .leading) {
                        Text("\(report.groups.count.formatted()) groupe(s) confirmé(s)").font(.headline)
                        Text("Jusqu’à \(StorageAmount.label(report.reclaimableBytesUpperBound)) après sélection")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !model.duplicateSelectedIDs.isEmpty {
                        Button("Mettre la sélection à la Corbeille", role: .destructive) { model.trashSelectedDuplicates() }
                    }
                }
                if report.groups.isEmpty {
                    Label("Aucun doublon confirmé au-dessus du seuil.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
                if report.groups.count > visibleGroupLimit {
                    Text("\(visibleGroupLimit) groupes affichés sur \(report.groups.count)").font(.caption).foregroundStyle(.secondary)
                    Button("Afficher 30 groupes supplémentaires") { visibleGroupLimit += 30 }
                }
                ForEach(report.groups.prefix(visibleGroupLimit)) { group in
                    DisclosureGroup {
                        ForEach(group.files) { file in
                            HStack {
                                Toggle("", isOn: Binding(
                                    get: { model.duplicateSelectedIDs.contains(file.id) },
                                    set: { model.setDuplicateSelected(file, in: group, selected: $0) }
                                ))
                                .labelsHidden()
                                VStack(alignment: .leading) {
                                    Text(file.url.lastPathComponent).lineLimit(1)
                                    Text(file.url.path).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                                Text(StorageAmount.label(file.allocatedSize)).monospacedDigit()
                                Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
                            }
                            .padding(.vertical, 2)
                        }
                    } label: {
                        HStack {
                            Text("\(group.files.count) copies de \(StorageAmount.label(group.logicalSizePerFile))")
                            Spacer()
                            Text("jusqu’à " + StorageAmount.label(group.reclaimableBytesUpperBound)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(.top, 8)
        }
    }

    private var phaseTitle: String {
        switch model.duplicateProgress?.phase {
        case .enumerating: "Recherche des candidats…"
        case .sampleHashing: "Comparaison des échantillons…"
        case .fullHashing: "Vérification SHA-256…"
        case .finalizing: "Finalisation…"
        case nil: "Analyse des doublons…"
        }
    }
}

/// The scan must finish first: shows that it is moving, and that nothing else is expected.
private struct CleanupWaitingView: View {
    @ObservedObject var status: ScanStatus

    var body: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text(status.isFinalizing ? "Analyse du disque : dernière étape…" : "Analyse du disque en cours…").font(.title2.bold())
            Text("\(status.progress.filesScanned.formatted(.number.locale(Locale(identifier: "fr_FR")))) fichiers lus").font(.headline).monospacedDigit()
            Text("Comptez plusieurs minutes pour un disque entier. Le nettoyage se calcule ensuite tout seul : vous pouvez faire autre chose.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
