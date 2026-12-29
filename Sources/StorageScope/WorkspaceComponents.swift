import StorageCore
import SwiftUI

private struct Surface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    let radius: CGFloat
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background(AppTheme.surface(scheme), in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(contrast == .increased ? Color.secondary : AppTheme.line(scheme), lineWidth: 1)
                .allowsHitTesting(false))
    }
}

extension View {
    func workspaceSurface(_ radius: CGFloat = 14) -> some View { modifier(Surface(radius: radius)) }
}

/// Used for the main window only. Dialogs keep the system's default and cancel buttons.
struct WorkspaceButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    var prominent = false
    var plain = false
    var compact = false
    var menu = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let border: Color = contrast == .increased ? .secondary : AppTheme.line(scheme)
        HStack(spacing: 7) {
            configuration.label
            if menu {
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
            .font(.system(size: 13, weight: prominent ? .semibold : .medium))
            .lineLimit(1).padding(.horizontal, compact ? 9 : 12).frame(height: compact ? (menu ? 32 : 30) : 34)
            .foregroundStyle(prominent ? .white : Color.primary)
            .background(prominent ? AppTheme.accent : plain ? .clear : AppTheme.surface(scheme), in: shape)
            .overlay(shape.strokeBorder(prominent || plain ? .clear : border).allowsHitTesting(false))
            .overlay(shape.fill(Color.primary.opacity(configuration.isPressed ? 0.1 : 0)).allowsHitTesting(false))
            .contentShape(shape).opacity(enabled ? 1 : 0.52)
    }
}

struct WorkspaceHeading: View {
    let title: String
    var subtitle: String = ""
    var search: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 26, weight: .bold)).lineLimit(1).minimumScaleFactor(0.82)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.system(size: 13)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(subtitle)
                }
            }.layoutPriority(1)
            Spacer(minLength: 0)
            if let search { WorkspaceSearch(placeholder: search) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WorkspaceSearch: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    let placeholder: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(placeholder, text: $model.searchText)
                .textFieldStyle(.plain).focused($focused)
                .accessibilityLabel(placeholder)
                .onExitCommand { if model.searchText.isEmpty { focused = false } else { model.searchText = "" } }
            if !model.searchText.isEmpty {
                Button("Effacer la recherche", systemImage: "xmark.circle.fill") {
                    model.searchText = ""; focused = true
                }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 11).frame(minWidth: 165, idealWidth: 235, maxWidth: 270, minHeight: 34)
        .workspaceSurface(8)
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(focused ? AppTheme.emphasis(scheme) : .clear, lineWidth: 1.5)
            .allowsHitTesting(false))
        .background(Button("Rechercher") { focused = true }.keyboardShortcut("f", modifiers: .command)
            .buttonStyle(.plain).accessibilityHidden(true).opacity(0).allowsHitTesting(false))
    }
}

/// A real menu, including checked choices and full keyboard navigation.
struct WorkspaceMenu<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let icon: String
    var active = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu(content: content) {
            Label(title, systemImage: icon)
                .labelStyle(.titleAndIcon)
        }
        .menuStyle(.button).buttonStyle(WorkspaceButton(compact: true, menu: true)).menuIndicator(.hidden)
        .fixedSize(horizontal: true, vertical: false)
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(active ? AppTheme.emphasis(scheme) : .clear)
            .allowsHitTesting(false))
    }
}

struct CapacityBar: View {
    @Environment(\.colorScheme) private var scheme
    let ratio: Double
    var tint: Color? = nil
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { area in
            ZStack(alignment: .leading) {
                Capsule().fill(AppTheme.track(scheme))
                Capsule().fill(tint ?? (ratio > 0.9 ? Color.orange : AppTheme.emphasis(scheme)))
                    .frame(width: area.size.width * min(1, max(0, ratio)))
            }
        }
        .frame(height: height).accessibilityHidden(true)
    }
}

struct SidebarDisk: View {
    let volume: StorageVolume

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: volume.isInternal ? "internaldrive" : "externaldrive").foregroundStyle(.secondary)
                Text(volume.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
            }
            if volume.statisticsAvailable && volume.capacity > 0 {
                CapacityBar(ratio: Double(volume.used) / Double(volume.capacity))
                Text("\(StorageAmount.label(volume.available)) libres sur \(StorageAmount.label(volume.capacity))")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                Text("Espace libre indisponible").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14).workspaceSurface(12)
        .accessibilityElement(children: .combine)
    }
}

struct WorkspaceGroupStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            configuration.label.font(.headline)
            configuration.content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).workspaceSurface()
    }
}
