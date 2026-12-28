import AppKit
import StorageCore
import SwiftUI

/// The page is written in French, whatever the language of the Mac.
@MainActor func size(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file, allowedUnits: [.mb, .gb, .tb], spellsOutZero: false).locale(Locale(identifier: "fr_FR")))
}

func items(_ count: Int) -> String { count > 1 ? "\(count) éléments" : "\(count) élément" }

/// Disk map, explained findings and measured result, at the top of the cleanup page.
struct GuidedCleanupPanel: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var guided: GuidedCleanupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let progress = guided.progress {
                GroupBox {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Text(progress.step).font(.headline)
                            Spacer()
                            Button("Annuler") { guided.cancelAnalysis() }
                        }
                        ProgressView(value: progress.fraction)
                        Text("Lecture des tailles, des dates et des projets. Rien n’est modifié.").font(.caption).foregroundStyle(.secondary)
                    }.padding(6)
                }
            }
            if !guided.message.isEmpty {
                HStack {
                    Label(guided.message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Button("Réessayer") { guided.analyze() }.disabled(model.operationsAreBusy)
                }
            }
            if guided.isRemoving {
                HStack { ProgressView().controlSize(.small); Text("Déplacement vers la Corbeille… macOS peut demander votre mot de passe.") }
            }
            GuidedResultPanel()
            if let report = guided.report {
                StorageMapPanel(map: report.map)
                findings(report)
            }
        }
        .sheet(item: Binding(get: { guided.plan.map(ReviewedPlan.init) }, set: { if $0 == nil { guided.plan = nil } })) { reviewed in
            GuidedConfirmationView(plan: reviewed.plan).environmentObject(guided)
        }
    }

    @ViewBuilder private func findings(_ report: GuidedCleanupReport) -> some View {
        let matching = report.findings.filter { matches($0) }
        VStack(alignment: .leading, spacing: 4) {
            Text("Ce que vous pouvez récupérer").font(.title2.bold())
            Text(report.findings.isEmpty ? "Aucun gros élément à trier en dehors des caches ci-dessous."
                : "Jusqu’à \(size(report.selectableBytes)) à cocher ci-dessous. Rien n’est coché d’avance : ouvrez « Détails » pour savoir ce que vous perdriez.")
                .font(.callout).foregroundStyle(.secondary)
        }
        ForEach(GuidedFindingKind.allCases.filter { kind in matching.contains { $0.kind == kind } }
            .sorted { total(matching, $0) > total(matching, $1) }, id: \.self) { kind in
            GuidedKindCard(kind: kind, findings: matching.filter { $0.kind == kind })
        }
        if matching.isEmpty, !report.findings.isEmpty { Text("Aucun élément ne correspond aux filtres.").foregroundStyle(.secondary) }
    }

    private func total(_ findings: [GuidedFinding], _ kind: GuidedFindingKind) -> Int64 { GuidedCleanupReport.bytes(of: findings.filter { $0.kind == kind }) }

    private func matches(_ finding: GuidedFinding) -> Bool {
        let search = model.searchText.trimmingCharacters(in: .whitespaces)
        return finding.size.reclaimableBytes >= model.sizeFilter.rawValue
            && (search.isEmpty || finding.title.localizedCaseInsensitiveContains(search) || finding.url.path.localizedCaseInsensitiveContains(search))
    }
}

private struct ReviewedPlan: Identifiable {
    let plan: GuidedRemovalPlan
    var id: String { plan.steps.map(\.id).joined(separator: "\n") }
}

// MARK: Disk map

private struct StorageMapPanel: View {
    let map: StorageMap
    @State private var opened: StorageMapGroup?

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 4) {
                Text("Ce qui remplit votre Mac").font(.title2.bold())
                Text("\(size(map.used)) occupés sur \(size(map.capacity)). Cliquez sur une ligne pour voir ses plus gros dossiers.")
                    .font(.callout).foregroundStyle(.secondary).padding(.bottom, 6)
                ForEach(map.entries) { entry in
                    StorageMapRow(entry: entry, share: map.used > 0 ? Double(entry.bytes) / Double(map.used) : 0,
                        isOpen: opened == entry.group) {
                        withAnimation(MotionTokens.enabled ? .snappy : nil) { opened = opened == entry.group ? nil : entry.group }
                    }
                }
            }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct StorageMapRow: View {
    let entry: StorageMapEntry
    let share: Double
    let isOpen: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: toggle) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: entry.group.symbol).font(.title3).foregroundStyle(.secondary).frame(width: 26)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(entry.group.title).font(.headline)
                            Spacer()
                            Text(size(entry.bytes)).font(.headline).monospacedDigit()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                .rotationEffect(.degrees(isOpen ? 90 : 0)).opacity(entry.parts.isEmpty ? 0 : 1)
                        }
                        // One hue: the bar only shows how much, the name says what.
                        GeometryReader { area in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.quaternary)
                                UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 3, bottomTrailingRadius: 4, topTrailingRadius: 4)
                                    .fill(entry.group == .unmeasured ? AnyShapeStyle(.secondary) : AnyShapeStyle(AppTheme.accent))
                                    .frame(width: max(3, area.size.width * min(1, share)))
                            }
                        }.frame(height: 6)
                        Text(entry.group.explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(.vertical, 7).contentShape(Rectangle())
            }
            .buttonStyle(.plain).allowsHitTesting(!entry.parts.isEmpty)
            .help("\(Int((share * 100).rounded())) % de l’espace occupé")
            .accessibilityLabel("\(entry.group.title), \(size(entry.bytes)), \(Int((share * 100).rounded())) pour cent de l’espace occupé")
            if isOpen {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(entry.parts) { StorageMapPartRow(part: $0) }
                }.padding(.leading, 38).padding(.bottom, 8)
            }
        }
    }
}

private struct StorageMapPartRow: View {
    @EnvironmentObject private var model: AppModel
    let part: StorageMapPart

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(part.url.path.abbreviatedHome).lineLimit(1).truncationMode(.middle)
                if let note = part.note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(size(part.bytes)).monospacedDigit().foregroundStyle(.secondary)
            Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([part.url]) }
        }
    }
}

// MARK: Findings

private struct GuidedKindCard: View {
    let kind: GuidedFindingKind
    let findings: [GuidedFinding]
    @State private var showsAll = false

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(kind.title, systemImage: kind.symbol).font(.headline)
                        Text(kind.explanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    let removable = GuidedCleanupReport.bytes(of: findings.filter { !$0.isBlocked && $0.removal != .inspectOnly })
                    if removable > 0 { Text(size(removable)).font(.headline).monospacedDigit() }
                    else { Text("À garder").font(.callout).foregroundStyle(.secondary) }
                }
                ForEach(showsAll ? findings : Array(findings.prefix(6))) { finding in
                    Divider()
                    GuidedFindingRow(finding: finding)
                }
                if findings.count > 6, !showsAll {
                    Button("Afficher les \(findings.count - 6) autres") { showsAll = true }
                }
            }.padding(5)
        }
    }
}

struct GuidedFindingRow: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var guided: GuidedCleanupModel
    let finding: GuidedFinding
    @State private var expanded: Bool

    init(finding: GuidedFinding, startsExpanded: Bool = false) {
        self.finding = finding
        _expanded = State(initialValue: startsExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Toggle("Sélectionner \(finding.title)", isOn: Binding(get: { guided.selectedIDs.contains(finding.id) }, set: { guided.setSelected(finding, $0) }))
                    .labelsHidden().disabled(!finding.canSelect || guided.isBusy).help(finding.canSelect ? "Ajouter à la sélection" : "Cet élément ne peut pas être choisi : voir « Détails »")
                VStack(alignment: .leading, spacing: 3) {
                    Text(finding.title).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Text(finding.url.path.abbreviatedHome).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    if !expanded, let check = finding.checks.first { GuidedCheckLabel(check: check) }
                }
                Spacer()
                Text(size(finding.size.reclaimableBytes)).monospacedDigit()
                Button(expanded ? "Masquer" : "Détails") { withAnimation(MotionTokens.enabled ? .snappy : nil) { expanded.toggle() } }
            }
            if expanded { details.padding(.leading, 28) }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            GuidedAnswer(question: "C’est quoi ?", answer: finding.summary)
            GuidedAnswer(question: "Si je le supprime ?", answer: finding.consequence)
            GuidedAnswer(question: "Pour le retrouver", answer: finding.recovery)
            VStack(alignment: .leading, spacing: 5) {
                Text("Vérifications").font(.caption.bold()).foregroundStyle(.secondary)
                ForEach(finding.checks, id: \.self) { GuidedCheckLabel(check: $0) }
            }
            if case .commands(let commands) = finding.removal { GuidedCommands(commands: commands) }
            HStack {
                Button("Voir dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([finding.url]) }
                if finding.isDirectory { Button("Explorer") { model.examineCleanupItem(finding.item) } }
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
    }
}

private struct GuidedAnswer: View {
    let question: String
    let answer: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(question).font(.caption.bold()).foregroundStyle(.secondary)
            Text(answer).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct GuidedCheckLabel: View {
    let check: GuidedCheck
    var body: some View {
        Label { Text(check.text).fixedSize(horizontal: false, vertical: true) } icon: {
            switch check.level {
            case .reassuring: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .attention: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .blocking: Image(systemName: "lock.fill").foregroundStyle(.red)
            }
        }.font(.caption)
    }
}

/// Apple's tool deletes for good: the person runs it, StorageScope never does.
private struct GuidedCommands: View {
    let commands: [String]
    @State private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("À faire dans le Terminal").font(.caption.bold()).foregroundStyle(.secondary)
            Text("Copiez, collez dans le Terminal, puis appuyez sur Entrée. La suppression est définitive et ne passe pas par la Corbeille.").font(.callout)
            Text(commands.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(.background, in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Button(copied ? "Copié" : "Copier", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(commands.joined(separator: "\n"), forType: .string)
                }
                Button("Ouvrir le Terminal") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")) }
            }
        }
    }
}

// MARK: Confirmation and result

struct GuidedConfirmationView: View {
    @EnvironmentObject private var guided: GuidedCleanupModel
    let plan: GuidedRemovalPlan

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(plan.ready.isEmpty ? "Rien ne peut être déplacé" : "Mettre \(items(plan.ready.count)) à la Corbeille ?").font(.title2.bold())
                Text(plan.ready.isEmpty ? "Les éléments choisis ont changé depuis l’analyse. Fermez cette fenêtre, puis recalculez."
                    : "\(size(plan.bytes)) à récupérer. Tout reste dans la Corbeille, d’où vous pouvez le remettre à sa place, tant que vous ne la videz pas.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(plan.steps) { step in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(step.finding.title).font(.headline)
                                Spacer()
                                Text(size(step.finding.size.reclaimableBytes)).monospacedDigit()
                            }
                            Text(step.finding.url.path.abbreviatedHome).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            if let error = step.error {
                                Label("Ne sera pas déplacé. \(error)", systemImage: "lock.fill").font(.callout).foregroundStyle(.red)
                            } else {
                                Text(step.finding.consequence).font(.callout).fixedSize(horizontal: false, vertical: true)
                                ForEach(step.finding.checks.filter { $0.level == .attention }, id: \.self) { GuidedCheckLabel(check: $0) }
                            }
                        }
                        Divider()
                    }
                }
            }
            HStack {
                Spacer()
                Button("Annuler") { guided.plan = nil }.keyboardShortcut(.cancelAction)
                Button("Mettre à la Corbeille", role: .destructive) { guided.confirm(plan) }
                    .buttonStyle(.borderedProminent).disabled(plan.ready.isEmpty)
            }
        }.padding(22).frame(minWidth: 560, idealWidth: 640, minHeight: 380, idealHeight: 520)
    }
}

private struct GuidedResultPanel: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var guided: GuidedCleanupModel

    var body: some View {
        if !guided.results.isEmpty || guided.availableBefore != nil {
            let moved = guided.results.filter { $0.status == .trashed }
            let others = guided.results.filter { $0.status != .trashed }
            GroupBox {
                VStack(alignment: .leading, spacing: 9) {
                    if !moved.isEmpty {
                        Label("\(items(moved.count)) dans la Corbeille : \(size(moved.reduce(0) { $0 + $1.finding.size.reclaimableBytes }))", systemImage: "checkmark.circle.fill").font(.headline)
                        Text("La place n’est rendue qu’après avoir vidé la Corbeille.").font(.callout)
                    }
                    if moved.contains(where: { $0.finding.removal == .finder }) {
                        Label("Un élément appartient à l’administrateur : videz la Corbeille depuis le Finder, qui demandera votre mot de passe.", systemImage: "key.fill").font(.callout)
                    }
                    ForEach(others) { result in
                        VStack(alignment: .leading, spacing: 2) {
                            Label("\(result.finding.title) est resté en place", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            if let message = result.message { Text(message).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    if let before = guided.availableBefore, let now = model.selectedVolume?.available {
                        Text("Espace libre : \(size(before)) au départ, \(size(now)) maintenant" + (now > before ? " (+\(size(now - before)))." : "."))
                            .font(.callout.weight(.medium)).monospacedDigit()
                    }
                    HStack {
                        Button("Vider la Corbeille…") { model.prepareEmptyTrash() }.disabled(model.operationsAreBusy)
                        if !guided.results.isEmpty { Button("Masquer le détail") { guided.dismissResults() } }
                    }
                }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

extension StorageMapGroup {
    var symbol: String {
        switch self {
        case .system: "gearshape.2.fill"
        case .applications: "app.fill"
        case .applicationData: "shippingbox.fill"
        case .tools: "hammer.fill"
        case .projects: "chevron.left.forwardslash.chevron.right"
        case .personal: "person.crop.circle"
        case .temporary: "hourglass"
        case .caches: "clock.arrow.circlepath"
        case .trash: "trash.fill"
        case .shared: "person.2.fill"
        case .other: "ellipsis.circle.fill"
        case .unmeasured: "eye.slash.fill"
        }
    }
}

extension GuidedFindingKind {
    var symbol: String {
        switch self {
        case .projectOutput: "hammer.fill"
        case .projectCopies: "square.on.square"
        case .installers: "arrow.down.circle.fill"
        case .manualTools: "wrench.and.screwdriver.fill"
        case .packageArchives: "archivebox.fill"
        case .dockerDisk: "cube.box.fill"
        case .simulators: "iphone"
        case .temporaryWork: "timer"
        case .recognizedItem: "sparkles"
        }
    }
}

extension String {
    /// `/Users/moi/Documents` reads as `~/Documents`.
    var abbreviatedHome: String { (self as NSString).abbreviatingWithTildeInPath }
}
