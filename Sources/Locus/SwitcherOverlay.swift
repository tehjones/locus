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
    private var hostingView: NSHostingView<SwitcherOverlayView>?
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

        let content = SwitcherOverlayView(
            items: items,
            selectedID: selectedID,
            onSelect: onSelect,
            onCommit: onCommit
        )
        let panel = panel ?? makePanel()
        if let hostingView {
            hostingView.rootView = content
        } else {
            let hostingView = NSHostingView(rootView: content)
            panel.contentView = hostingView
            self.hostingView = hostingView
        }
        panel.setFrame(frame(for: items.count, on: display), display: true)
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

    private func frame(for itemCount: Int, on display: DisplayInfo) -> CGRect {
        let maxWidth = max(display.appKitFrame.width - 80, 180)
        let width = min(max(CGFloat(itemCount) * 96 + 32, 180), maxWidth)
        let height: CGFloat = 116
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

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(items) { item in
                        VStack(spacing: 7) {
                            Image(nsImage: item.icon)
                                .resizable()
                                .frame(width: 48, height: 48)
                            Text(item.name)
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(width: 78)
                        }
                        .id(item.id)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 6)
                        .background(item.id == selectedID ? Color.accentColor.opacity(0.24) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(item.id == selectedID ? Color.accentColor.opacity(0.85) : Color.clear, lineWidth: 2)
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 8))
                        .onTapGesture {
                            onSelect(item.id)
                            onCommit()
                        }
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
            withAnimation(.easeOut(duration: 0.08)) {
                proxy.scrollTo(id, anchor: .center)
            }
        }
    }
}
