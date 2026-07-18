import AppKit
import LocusCore
import QuartzCore
import SwiftUI

struct SwitcherOverlayItem: Identifiable {
    let id: String
    let name: String
    let icon: NSImage
}

private enum SwitcherMetrics {
    static let iconSize: CGFloat = 80
    static let itemPadding: CGFloat = 12
    static let itemSpacing: CGFloat = 14
    static let horizontalPadding: CGFloat = 24
    static let panelHeight: CGFloat = 168
    static let panelCornerRadius: CGFloat = 22
    static let itemCornerRadius: CGFloat = 16

    static var itemWidth: CGFloat {
        iconSize + itemPadding * 2
    }

    static func contentWidth(for itemCount: Int) -> CGFloat {
        guard itemCount > 0 else {
            return horizontalPadding * 2
        }
        return CGFloat(itemCount) * itemWidth
            + CGFloat(itemCount - 1) * itemSpacing
            + horizontalPadding * 2
    }
}

private enum OverlayContentKind {
    case switcher
    case message
}

private final class SwitcherOverlayModel: ObservableObject {
    @Published private(set) var items: [SwitcherOverlayItem] = []
    @Published private(set) var selectedID: String?
    @Published private(set) var scrollsSelection = false

    private var onSelect: ((String) -> Void)?
    private var onCommit: (() -> Void)?

    func matches(_ candidates: [CandidateApp]) -> Bool {
        items.count == candidates.count && zip(items, candidates).allSatisfy { item, candidate in
            item.id == candidate.id && item.name == candidate.name
        }
    }

    func update(
        items: [SwitcherOverlayItem]?,
        selectedID: String?,
        scrollsSelection: Bool,
        onSelect: @escaping (String) -> Void,
        onCommit: @escaping () -> Void
    ) {
        self.onSelect = onSelect
        self.onCommit = onCommit
        if let items {
            self.items = items
        }
        if self.selectedID != selectedID {
            self.selectedID = selectedID
        }
        if self.scrollsSelection != scrollsSelection {
            self.scrollsSelection = scrollsSelection
        }
    }

    func selectAndCommit(_ id: String) {
        onSelect?(id)
        onCommit?()
    }
}

final class SwitcherOverlayController {
    private var panel: NSPanel?
    private var hostingView: NSHostingView<AnyView>?
    private var itemCache: [String: SwitcherOverlayItem] = [:]
    private let model = SwitcherOverlayModel()
    private var contentKind: OverlayContentKind?
    private var visibilityGeneration = 0

    func prewarmIcons() {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        prewarmIcons(apps[...])
    }

    func show(
        candidates: [CandidateApp],
        selectedID: String?,
        on display: DisplayInfo,
        onSelect: @escaping (String) -> Void,
        onCommit: @escaping () -> Void
    ) {
        let items: [SwitcherOverlayItem]?
        if model.matches(candidates) {
            items = nil
        } else {
            pruneItemCache(for: candidates)
            items = candidates.map { item(for: $0) }
        }
        let frame = switcherFrame(for: candidates.count, on: display)
        model.update(
            items: items,
            selectedID: selectedID,
            scrollsSelection: SwitcherMetrics.contentWidth(for: candidates.count) > frame.width,
            onSelect: onSelect,
            onCommit: onCommit
        )

        let content = contentKind == .switcher ? nil : AnyView(SwitcherOverlayView(model: model))
        contentKind = .switcher
        present(content, frame: frame)
    }

    func showMessage(_ message: String, on display: DisplayInfo) {
        let content = AnyView(SwitcherFeedbackView(message: message))
        contentKind = .message
        let width = min(max(display.appKitFrame.width - 80, 180), 320)
        let frame = CGRect(
            x: display.appKitFrame.midX - width / 2,
            y: display.appKitFrame.midY - 38,
            width: width,
            height: 76
        )
        present(content, frame: frame)
    }

    private func present(_ content: AnyView?, frame: CGRect) {
        let panel = panel ?? makePanel()
        visibilityGeneration += 1
        if let content {
            if let hostingView {
                hostingView.rootView = content
            } else {
                let hostingView = NSHostingView(rootView: content)
                panel.contentView = hostingView
                self.hostingView = hostingView
            }
        }

        guard !panel.isVisible else {
            panel.alphaValue = 1
            if panel.frame != frame {
                panel.setFrame(frame, display: true)
            }
            self.panel = panel
            return
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let initialFrame = reduceMotion ? frame : scaledFrame(frame, scale: 0.98)
        panel.alphaValue = 0
        panel.setFrame(initialFrame, display: true)
        panel.orderFrontRegardless()
        self.panel = panel

        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion ? 0.08 : 0.1
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            if !reduceMotion {
                panel.animator().setFrame(frame, display: true)
            }
        }
    }

    func hide() {
        guard let panel, panel.isVisible else {
            return
        }

        visibilityGeneration += 1
        let generation = visibilityGeneration
        let visibleFrame = panel.frame
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let hiddenFrame = reduceMotion ? visibleFrame : scaledFrame(visibleFrame, scale: 0.98)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion ? 0.08 : 0.1
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            if !reduceMotion {
                panel.animator().setFrame(hiddenFrame, display: true)
            }
        } completionHandler: { [weak self, weak panel] in
            guard let self, let panel, self.visibilityGeneration == generation else {
                return
            }
            panel.orderOut(nil)
            panel.alphaValue = 1
            panel.setFrame(visibleFrame, display: false)
        }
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
        let width = min(max(SwitcherMetrics.contentWidth(for: itemCount), 180), maxWidth)
        let height = SwitcherMetrics.panelHeight
        return CGRect(
            x: display.appKitFrame.midX - width / 2,
            y: display.appKitFrame.midY - height / 2,
            width: width,
            height: height
        )
    }

    private func scaledFrame(_ frame: CGRect, scale: CGFloat) -> CGRect {
        frame.insetBy(
            dx: frame.width * (1 - scale) / 2,
            dy: frame.height * (1 - scale) / 2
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
        if let app = NSRunningApplication(processIdentifier: candidate.pid),
           let icon = app.icon {
            return icon
        }

        if let bundleID = candidate.bundleID,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }

        return NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
    }

    private func prewarmIcons(_ apps: ArraySlice<NSRunningApplication>) {
        guard let app = apps.first else {
            return
        }

        let id = app.bundleIdentifier ?? "pid:\(app.processIdentifier)"
        if itemCache[id] == nil,
           let name = app.localizedName,
           let icon = app.icon {
            itemCache[id] = SwitcherOverlayItem(id: id, name: name, icon: icon)
        }

        let remainingApps = apps.dropFirst()
        guard !remainingApps.isEmpty else {
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak self] in
            self?.prewarmIcons(remainingApps)
        }
    }
}

private struct SwitcherOverlayView: View {
    @ObservedObject var model: SwitcherOverlayModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Namespace private var selectionNamespace

    var body: some View {
        VStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: SwitcherMetrics.itemSpacing) {
                        ForEach(model.items) { item in
                            SwitcherItemButton(
                                item: item,
                                isSelected: item.id == model.selectedID,
                                selectionNamespace: selectionNamespace,
                                onCommit: {
                                    model.selectAndCommit(item.id)
                                }
                            )
                            .id(item.id)
                        }
                    }
                    .padding(.horizontal, SwitcherMetrics.horizontalPadding)
                    .padding(.vertical, 8)
                }
                .frame(height: 120)
                .onAppear {
                    scroll(to: model.selectedID, proxy: proxy)
                }
                .onChange(of: model.selectedID) { selectedID in
                    scroll(to: selectedID, proxy: proxy)
                }
            }

            Text(selectedName)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity)
                .frame(height: 22)
                .padding(.horizontal, SwitcherMetrics.horizontalPadding)
                .padding(.bottom, 18)
                .accessibilityHidden(true)
        }
        .background(.thickMaterial)
        .clipShape(RoundedRectangle(cornerRadius: SwitcherMetrics.panelCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: SwitcherMetrics.panelCornerRadius)
                .stroke(Color.primary.opacity(contrast == .increased ? 0.24 : 0.1), lineWidth: 1)
        }
    }

    private var selectedName: String {
        model.items.first { $0.id == model.selectedID }?.name ?? ""
    }

    private func scroll(to id: String?, proxy: ScrollViewProxy) {
        guard model.scrollsSelection, let id else { return }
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
    let selectionNamespace: Namespace.ID
    let onCommit: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: onCommit) {
            Image(nsImage: item.icon)
                .resizable()
                .frame(width: SwitcherMetrics.iconSize, height: SwitcherMetrics.iconSize)
                .accessibilityHidden(true)
        }
        .buttonStyle(SwitcherItemButtonStyle(
            isSelected: isSelected,
            isHovered: isHovered,
            reduceMotion: reduceMotion,
            selectionNamespace: selectionNamespace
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
    let selectionNamespace: Namespace.ID

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(SwitcherMetrics.itemPadding)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: SwitcherMetrics.itemCornerRadius)
                        .fill(Color.accentColor.opacity(configuration.isPressed ? 0.28 : 0.18))
                        .overlay {
                            RoundedRectangle(cornerRadius: SwitcherMetrics.itemCornerRadius)
                                .stroke(Color.accentColor.opacity(0.9), lineWidth: 1.5)
                        }
                        .matchedGeometryEffect(id: "selection", in: selectionNamespace)
                } else if isHovered {
                    RoundedRectangle(cornerRadius: SwitcherMetrics.itemCornerRadius)
                        .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : 0.08))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: SwitcherMetrics.itemCornerRadius))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
            .animation(
                reduceMotion ? nil : .interactiveSpring(response: 0.22, dampingFraction: 1, blendDuration: 0),
                value: isSelected
            )
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: isHovered)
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
