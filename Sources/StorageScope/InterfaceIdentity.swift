import AppKit
import StorageCore
import SwiftUI

enum AppIdentity {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    static var title: String { "StorageScope · v" + version }
}

extension ItemCategory {
    var symbol: String {
        switch self {
        case .application: "app.fill"
        case .applicationData: "shippingbox.fill"
        case .image: "photo.fill"
        case .video: "film.fill"
        case .audio: "waveform"
        case .document: "doc.fill"
        case .archive: "archivebox.fill"
        case .development: "hammer.fill"
        case .virtualMachine: "cube.box.fill"
        case .backup: "externaldrive.badge.timemachine"
        case .mailAndMessages: "envelope.fill"
        case .cacheAndLogs: "bolt.horizontal.circle.fill"
        case .systemAndLibrary: "gearshape.2.fill"
        case .other: "ellipsis.circle.fill"
        }
    }
    var tint: Color {
        switch self {
        case .application: AppTheme.color(0x8457D9)
        case .applicationData: AppTheme.color(0x565ED5)
        case .image: AppTheme.color(0xCB3979)
        case .video: AppTheme.color(0xE27732)
        case .audio: AppTheme.color(0xD44753)
        case .document: AppTheme.color(0x3479D6)
        case .archive: AppTheme.color(0xA4643F)
        case .development: AppTheme.color(0x168D79)
        case .virtualMachine: AppTheme.color(0x248FAF)
        case .backup: AppTheme.color(0x248691)
        case .mailAndMessages: AppTheme.color(0x399455)
        case .cacheAndLogs: AppTheme.color(0xBE811E)
        case .systemAndLibrary: AppTheme.color(0x747F93)
        case .other: AppTheme.color(0x64748B)
        }
    }
}

@MainActor enum BriocheBrand {
    static let url = EpicGuideResources.bundle.url(forResource: "logo-brioche", withExtension: "png", subdirectory: "Branding")
    static let image = url.flatMap(NSImage.init(contentsOf:)) ?? NSImage(systemSymbolName: "app", accessibilityDescription: "StorageScope")!
}

struct BriocheLogo: View {
    var body: some View {
        Image(nsImage: BriocheBrand.image).renderingMode(.original).resizable().interpolation(.high).scaledToFit()
            .accessibilityLabel("Logo La Brioche")
    }
}

struct BriocheLoadingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var raised = false
    let message: String
    let cancel: () -> Void
    var body: some View {
        VStack(spacing: 16) {
            BriocheLogo()
                .frame(width: 82, height: 82).clipShape(RoundedRectangle(cornerRadius: 16))
                .offset(y: raised && !reduceMotion ? -7 : 0)
                .opacity(raised || reduceMotion ? 1 : 0.6)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: raised)
                .accessibilityHidden(true)
            Text(message).multilineTextAlignment(.center).font(.headline)
            Button("Annuler le chargement", action: cancel)
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.background).onAppear { raised = true }
    }
}

struct CategoryOverview: View {
    @EnvironmentObject private var model: AppModel
    let report: CategoryReport
    private var sorted: [CategorySummary] {
        report.summaries.filter { $0.allocatedBytes > 0 }.sorted { $0.allocatedBytes > $1.allocatedBytes }
    }
    var body: some View {
        let categories = sorted
        HStack(spacing: 16) {
            ZStack {
                Canvas { context, size in
                    let total = Double(max(1, report.identifiedAllocatedBytes))
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    var angle = -90.0
                    for summary in categories {
                        let end = angle + Double(summary.allocatedBytes) / total * 360
                        var path = Path()
                        path.addArc(center: center, radius: min(size.width, size.height) / 2 - 6,
                                    startAngle: .degrees(angle), endAngle: .degrees(end), clockwise: false)
                        context.stroke(path, with: .color(summary.category.tint), lineWidth: 9)
                        angle = end
                    }
                }.accessibilityHidden(true)
                VStack(spacing: 1) {
                    Text(StorageAmount.label(report.identifiedAllocatedBytes))
                        .font(.system(size: 12, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    Text(report.isComplete ? "identifiés" : "partiels").font(.caption2).foregroundStyle(.secondary)
                }.frame(width: 64)
            }.frame(width: 91, height: 91).accessibilityElement(children: .combine)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 9) {
                ForEach(categories.prefix(4)) { summary in
                    Button { model.openCategory(summary.category) } label: {
                        HStack(spacing: 7) {
                            Circle().fill(summary.category.tint).frame(width: 9, height: 9)
                            Text(summary.category.rawValue).lineLimit(1)
                            Spacer(minLength: 0)
                            Text(StorageAmount.label(summary.allocatedBytes))
                                .fontWeight(.semibold).monospacedDigit()
                        }.font(.system(size: 12)).padding(.horizontal, 6).frame(height: 27)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(summary.category.rawValue) · \(summary.fileCount.formatted()) fichiers")
                }
            }.frame(maxWidth: .infinity)
        }.frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 15).padding(.vertical, 8)
    }
}
