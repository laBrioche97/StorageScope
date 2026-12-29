import AppKit
import StorageCore
import SwiftUI

struct FolderBubblesView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var explorerState: ExplorerPresentation
    var body: some View {
        let _ = explorerState.currentDirectory
        GeometryReader { proxy in
            VStack(alignment: .leading, spacing: 8) {
                Text(model.bubbleMessage).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2).help(model.bubbleMessage)
                if model.isScanning {
                    HStack { ProgressView().controlSize(.small); Text("Analyse du disque en cours — tailles partielles"); Button("Annuler") { model.cancelExplorerLoading() } }
                }
                if proxy.size.width >= 630 {
                    HSplitView {
                        ExplorerListTable(items: model.explorerVisibleItems).disabled(model.explorerPendingDirectory != nil).frame(minWidth: 270, idealWidth: 320)
                        FolderBubbleDiagram().frame(minWidth: 280)
                    }
                } else {
                    VSplitView {
                        FolderBubbleDiagram().frame(minHeight: 160)
                        ExplorerListTable(items: model.explorerVisibleItems).disabled(model.explorerPendingDirectory != nil).frame(minHeight: 130)
                    }
                }
                Text("Surfaces proportionnelles · Les espaces entre bulles ne représentent pas l’espace libre.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(12)
        }.onAppear { model.ensureBubbleAnalysis() }
    }
}

enum BubbleGeometry {
    static func rect(_ node: FolderBubble, size: CGSize) -> CGRect {
        let diameter = max(0, min(size.width, size.height) - 12)
        let radius = CGFloat(node.circle.radius) * diameter / 2
        return CGRect(x: size.width / 2 + CGFloat(node.circle.x) * diameter / 2 - radius,
                      y: size.height / 2 + CGFloat(node.circle.y) * diameter / 2 - radius,
                      width: radius * 2, height: radius * 2)
    }
}

private struct FolderBubbleDiagram: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var explorerState: ExplorerPresentation
    private var nodes: [FolderBubble] { model.bubbleFrame?.folders ?? [] }
    var body: some View {
        let _ = explorerState.currentDirectory
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                FolderBubbleDrawing(nodes: nodes).allowsHitTesting(false)
                NativeBubbleControls(model: model, nodes: nodes, enabled: model.explorerPendingDirectory == nil)
                if nodes.isEmpty && !model.bubbleIsLoading && !model.explorerIsLoading && !model.isScanning {
                    ContentUnavailableView("Aucun élément mesuré", systemImage: "folder", description: Text(model.explorerIssues.first?.message ?? "Les tailles inconnues restent disponibles dans la liste."))
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
                if model.explorerLoaderVisible || (model.bubbleIsLoading && model.bubbleFrame == nil) || model.isScanning && model.bubbleFrame?.totalBytes == nil {
                    BriocheLoadingView(message: model.explorerIsLoading ? "Lecture du dossier…" : model.isScanning ? "Analyse du disque…" : "Préparation du graphique…", cancel: model.cancelExplorerLoading)
                        .frame(width: min(260, proxy.size.width), height: 160).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10)).position(x: max(130, proxy.size.width - 135), y: 85)
                }
            }
            .onAppear { model.resizeBubbleLayout(width: proxy.size.width, height: proxy.size.height) }
            .onChange(of: proxy.size) { _, size in model.resizeBubbleLayout(width: size.width, height: size.height) }
        }
        .softTransition(model.navigationRevision.uuidString, duration: MotionTokens.navigation, back: model.navigationBack, anchor: model.navigationAnchor)
    }
}

private struct FolderBubbleDrawing: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var explorerState: ExplorerPresentation
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    let nodes: [FolderBubble]
    var body: some View {
        let _ = explorerState.currentDirectory
        Canvas { context, size in
            for node in nodes {
                let rect = BubbleGeometry.rect(node, size: size)
                let path = Path(ellipseIn: rect.insetBy(dx: 1, dy: 1))
                let color: Color = node.isAggregate ? Color(red: 0.34, green: 0.38, blue: 0.46) : node.isDirectory ? AppTheme.accent : Color(red: 0.31, green: 0.32, blue: 0.73)
                context.fill(path, with: .linearGradient(Gradient(colors: [color.opacity(0.93), color]), startPoint: CGPoint(x: rect.minX, y: rect.minY), endPoint: CGPoint(x: rect.maxX, y: rect.maxY)))
                let matched = model.explorerHoveredID == node.path || model.selectedIDs.contains(node.path) || !model.searchText.isEmpty && node.name.localizedCaseInsensitiveContains(model.searchText)
                context.stroke(path, with: .color(Color.primary.opacity(differentiateWithoutColor || matched ? 1 : 0.12)), lineWidth: matched ? 3 : 1)
                if rect.width >= 70 {
                    let size = min(15, max(11, rect.width / 10))
                    let limit = max(4, Int(rect.width * 0.72 / (size * 0.62)))
                    let shortName = node.name.count > limit ? String(node.name.prefix(limit - 1)) + "…" : node.name
                    let name = Text(shortName).font(.system(size: size, weight: .semibold)).foregroundColor(.white)
                    let amount = Text(ByteCountFormatter.storage.string(fromByteCount: node.bytes))
                        .font(.system(size: max(10, size - 1))).foregroundColor(.white)
                    context.draw(context.resolve(name), at: CGPoint(x: rect.midX, y: rect.midY - size * 0.65))
                    context.draw(context.resolve(amount), at: CGPoint(x: rect.midX, y: rect.midY + size * 0.7))
                }
            }
        }.accessibilityHidden(true)
    }
}
