import AppKit
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    @Published var isAccessibilityTrusted = false
    @Published var lastDumpSummary = "No dump yet"

    private let displayResolver = DisplayResolver()
    private let windowProvider = WindowProvider()
    private var permissionTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        refreshAccessibilityState()
        requestAccessibilityPermission()

        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshAccessibilityState()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
    }

    func requestAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        isAccessibilityTrusted = AXIsProcessTrustedWithOptions(options)
    }

    func dumpActiveDisplayWindows() {
        let windows = windowProvider.snapshot()
        guard let display = displayResolver.activeDisplay(from: windows) else {
            print("Locus: no active display found")
            lastDumpSummary = "No active display found"
            return
        }

        let candidates = windowProvider.candidates(on: display, windows: windows)
        print("")
        print("Locus active display: \(display.name) id=\(display.id) frame=\(Self.describe(display.frame))")

        if candidates.isEmpty {
            print("No candidate apps found on active display.")
        } else {
            for app in candidates {
                print("- \(app.name) pid=\(app.pid) bundle=\(app.bundleID ?? "none") windows=\(app.windows.count)")
                for window in app.windows {
                    let title = window.title.map { " title=\"\($0)\"" } ?? ""
                    print("  window=\(window.id) bounds=\(Self.describe(window.bounds))\(title)")
                }
            }
        }

        lastDumpSummary = "\(candidates.count) apps on \(display.name)"
    }

    private func refreshAccessibilityState() {
        isAccessibilityTrusted = AXIsProcessTrusted()
    }

    private static func describe(_ rect: CGRect) -> String {
        "x=\(Int(rect.origin.x)) y=\(Int(rect.origin.y)) w=\(Int(rect.width)) h=\(Int(rect.height))"
    }
}
