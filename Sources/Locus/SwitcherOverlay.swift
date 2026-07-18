import AppKit
import LocusCore
import SwiftUI

struct SwitcherOverlayItem: Identifiable {
    let id: String
    let name: String
    let icon: NSImage
}

final class SwitcherOverlayController {
    private var panel: NSPanel?
    private var hostingView: NSHostingView<AnyView>?
    private var itemCache: [String: SwitcherOverlayItem] = [:]

    func show(
        candidates: [CandidateApp],
        selectedID: String?,
        on display: DisplayInfo,
        onSelect: @escaping (String) -> Void,
        onCommit: @escaping () -> Void
    ) {
        pruneItemCache(for: candidates)
        let items = candidates.map { item(for: $0) }

        let content = AnyView(SwitcherOverlayView(
            items: items,
            selectedID: selectedID,
            onSelect: onSelect,
            onCommit: onCommit
        ))
        present(content, frame: switcherFrame(for: items.count, on: display))
    }

    func showMessage(_ message: String, on display: DisplayInfo) {
        let content = AnyView(SwitcherFeedbackView(message: message))
        let width = min(max(display.appKitFrame.width - 80, 180), 320)
        let frame = CGRect(
            x: display.appKitFrame.midX - width / 2,
            y: display.appKitFrame.midY - 38,
            width: width,
            height: 76
        )
        present(content, frame: frame)
    }

    private func present(_ content: AnyView, frame: CGRect) {
        let panel = panel ?? makePanel()
        if let hostingView {
            hostingView.rootView = content
        } else {
            let hostingView = NSHostingView(rootView: content)
            panel.contentView = hostingView
            self.hostingView = hostingView
        }
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        return panel
    }

    private func switcherFrame(for itemCount: Int, on display: DisplayInfo) -> CGRect {
        let maxWidth = max(display.appKitFrame.width - 80, 180)
        let width = min(max(CGFloat(itemCount) * 96 + 32, 180), maxWidth)
        let height: CGFloat = 132
        return CGRect(
            x: display.appKitFrame.midX - width / 2,
            y: display.appKitFrame.midY - height / 2,
            width: width,
            height: height
        )
    }

    private func item(for candidate: CandidateApp) -> SwitcherOverlayItem {
        if let cached = itemCache[candidate.id], cached.name == candidate.name {
            return cached
        }

        let item = SwitcherOverlayItem(
            id: candidate.id,
            name: candidate.name,
            icon: icon(for: candidate)
        )
        itemCache[candidate.id] = item
        return item
    }

    private func pruneItemCache(for candidates: [CandidateApp]) {
        let liveIDs = Set(candidates.map(\.id))
        itemCache = itemCache.filter { id, _ in
            liveIDs.contains(id) || !id.hasPrefix("pid:")
        }
    }

    private func icon(for candidate: CandidateApp) -> NSImage {
        if let bundleID = candidate.bundleID,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }

        if let app = NSRunningApplication(processIdentifier: candidate.pid),
           let icon = app.icon {
            return icon
        }

        return NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
    }
}

struct SwitcherOverlayView: View {
    let items: [SwitcherOverlayItem]
    let selectedID: String?
    let onSelect: (String) -> Void
    let onCommit: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(items) { item in
                        SwitcherItemButton(
                            item: item,
                            isSelected: item.id == selectedID,
                            onCommit: {
                                onSelect(item.id)
                                onCommit()
                            }
                        )
                        .id(item.id)
                    }
                }
                .padding(12)
            }
            .onAppear {
                scroll(to: selectedID, proxy: proxy)
            }
            .onChange(of: selectedID) { selectedID in
                scroll(to: selectedID, proxy: proxy)
            }
        }
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func scroll(to id: String?, proxy: ScrollViewProxy) {
        guard let id else { return }
        DispatchQueue.main.async {
            if reduceMotion {
                proxy.scrollTo(id, anchor: .center)
            } else {
                withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 1.0, blendDuration: 0)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
    }
}

private struct SwitcherItemButton: View {
    let item: SwitcherOverlayItem
    let isSelected: Bool
    let onCommit: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: onCommit) {
            VStack(spacing: 7) {
                Image(nsImage: item.icon)
                    .resizable()
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)
                Text(item.name)
                    .font(.caption.weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .truncationMode(.tail)
                    .frame(width: 84)
                    .frame(minHeight: 28, alignment: .top)
            }
        }
        .buttonStyle(SwitcherItemButtonStyle(
            isSelected: isSelected,
            isHovered: isHovered,
            reduceMotion: reduceMotion
        ))
        .onHover { isHovered = $0 }
        .accessibilityLabel(item.name)
        .accessibilityHint("Switch to \(item.name)")
        .help(item.name)
    }
}

private struct SwitcherItemButtonStyle: ButtonStyle {
    let isSelected: Bool
    let isHovered: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.vertical, 8)
            .padding(.horizontal, 6)
            .background(backgroundColor(isPressed: configuration.isPressed))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSelected ? Color.accentColor.opacity(0.85) : Color.clear, lineWidth: 2)
            }
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: isHovered)
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        if isPressed {
            return Color.accentColor.opacity(0.34)
        }
        if isSelected {
            return Color.accentColor.opacity(0.24)
        }
        if isHovered {
            return Color.primary.opacity(0.08)
        }
        return .clear
    }
}

private struct SwitcherFeedbackView: View {
    let message: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text(message)
                .font(.callout.weight(.medium))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 18)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}
