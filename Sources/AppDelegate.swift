import AppKit
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    @Published var isAccessibilityTrusted = false
    @Published var isKeyboardInterceptorRunning = false
    @Published var lastDumpSummary = "No dump yet"

    private let displayResolver = DisplayResolver()
    private let windowProvider = WindowProvider()
    private let windowActivator = WindowActivator()
    private let overlayController = SwitcherOverlayController()
    private var keyboardInterceptor: KeyboardInterceptor?
    private var appActivationObserver: NSObjectProtocol?
    private var permissionTimer: Timer?
    private var recentAppIDs: [String] = []
    private var cycleCandidates: [CandidateApp] = []
    private var cycleCandidateIDs: [String] = []
    private var cycleSelectedID: String?
    private var cycleResetWorkItem: DispatchWorkItem?
    private let cycleTimeout: TimeInterval = 6.0

    func applicationDidFinishLaunching(_ notification: Notification) {
        refreshAccessibilityState()
        requestAccessibilityPermission()
        recordFrontmostApp()
        startAppActivationObserver()

        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshAccessibilityState()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        resetCycleSession()
        keyboardInterceptor?.stop()
        if let appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appActivationObserver)
        }
    }

    func requestAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        isAccessibilityTrusted = AXIsProcessTrustedWithOptions(options)
        syncKeyboardInterceptor()
    }

    func dumpActiveDisplayWindows() {
        guard let (display, candidates) = currentCandidates() else {
            print("Locus: no active display found")
            lastDumpSummary = "No active display found"
            return
        }

        let orderedCandidates = ordered(candidates)
        print("")
        print("Locus active display: \(display.name) id=\(display.id) frame=\(Self.describe(display.frame))")

        if orderedCandidates.isEmpty {
            print("No candidate apps found on active display.")
        } else {
            for app in orderedCandidates {
                print("- \(app.name) pid=\(app.pid) bundle=\(app.bundleID ?? "none") windows=\(app.windows.count)")
                for window in app.windows {
                    let title = window.title.map { " title=\"\($0)\"" } ?? ""
                    print("  window=\(window.id) bounds=\(Self.describe(window.bounds))\(title)")
                }
            }
        }

        lastDumpSummary = "\(orderedCandidates.count) apps on \(display.name)"
    }

    private func refreshAccessibilityState() {
        isAccessibilityTrusted = AXIsProcessTrusted()
        syncKeyboardInterceptor()
    }

    private func syncKeyboardInterceptor() {
        guard isAccessibilityTrusted else {
            keyboardInterceptor?.stop()
            keyboardInterceptor = nil
            isKeyboardInterceptorRunning = false
            return
        }

        guard keyboardInterceptor == nil else {
            isKeyboardInterceptorRunning = keyboardInterceptor?.isRunning == true
            return
        }

        let interceptor = KeyboardInterceptor(
            onStep: { [weak self] direction in
                self?.stepSwitcher(direction: direction)
            },
            onCommit: { [weak self] in
                self?.commitSwitcher()
            },
            onCancel: { [weak self] in
                self?.cancelSwitcher()
            }
        )
        if interceptor.start() {
            keyboardInterceptor = interceptor
            isKeyboardInterceptorRunning = true
        } else {
            isKeyboardInterceptorRunning = false
        }
    }

    private func stepSwitcher(direction: SwitchDirection) {
        guard let (display, candidates) = currentCandidates() else {
            print("Locus: no candidate display found")
            return
        }

        let orderedCandidates = ordered(candidates)
        guard orderedCandidates.count > 1 else {
            print("Locus: not enough candidates to switch")
            resetCycleSession()
            return
        }

        let currentID = NSWorkspace.shared.frontmostApplication.flatMap(Self.appID)
        let cycleCandidates = candidatesForCycle(orderedCandidates, currentID: currentID)
        let selectedID = cycleSelectedID ?? currentID
        let selectedIndex = selectedID.flatMap { id in
            cycleCandidates.firstIndex { $0.id == id }
        }

        let targetIndex: Int
        switch direction {
        case .forward:
            targetIndex = selectedIndex.map { ($0 + 1) % cycleCandidates.count } ?? 0
        case .backward:
            targetIndex = selectedIndex.map { ($0 - 1 + cycleCandidates.count) % cycleCandidates.count } ?? cycleCandidates.count - 1
        }

        let target = cycleCandidates[targetIndex]
        cycleSelectedID = target.id
        scheduleCycleReset()
        overlayController.show(candidates: cycleCandidates, selectedID: target.id, on: display)
        lastDumpSummary = "Selected \(target.name)"
        print("Locus test selection: \(target.name)")
    }

    private func commitSwitcher() {
        guard let selectedID = cycleSelectedID,
              let target = cycleCandidates.first(where: { $0.id == selectedID }) else {
            resetCycleSession()
            return
        }

        activate(target)
        lastDumpSummary = "Switched to \(target.name)"
        print("Locus test switch: \(target.name)")
        resetCycleSession()
    }

    private func cancelSwitcher() {
        print("Locus test switch cancelled")
        resetCycleSession()
    }

    private func candidatesForCycle(_ candidates: [CandidateApp], currentID: String?) -> [CandidateApp] {
        let currentIDs = candidates.map(\.id)
        let canReuseCycle = !cycleCandidateIDs.isEmpty && Set(cycleCandidateIDs) == Set(currentIDs)

        if canReuseCycle {
            let candidateByID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) })
            let frozenCandidates = cycleCandidateIDs.compactMap { candidateByID[$0] }
            if frozenCandidates.count > 1 {
                cycleCandidates = frozenCandidates
                return frozenCandidates
            }
        }

        cycleCandidates = candidates
        cycleCandidateIDs = currentIDs
        cycleSelectedID = currentID.flatMap { id in
            currentIDs.contains(id) ? id : nil
        }
        return candidates
    }

    private func scheduleCycleReset() {
        cycleResetWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.resetCycleSession()
        }
        cycleResetWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + cycleTimeout, execute: work)
    }

    private func resetCycleSession() {
        cycleResetWorkItem?.cancel()
        cycleResetWorkItem = nil
        overlayController.hide()
        cycleCandidates = []
        cycleCandidateIDs = []
        cycleSelectedID = nil
    }

    private func currentCandidates() -> (DisplayInfo, [CandidateApp])? {
        let windows = windowProvider.snapshot()
        guard let display = displayResolver.activeDisplay(from: windows) else {
            return nil
        }
        return (display, windowProvider.candidates(on: display, windows: windows))
    }

    private func ordered(_ candidates: [CandidateApp]) -> [CandidateApp] {
        candidates.enumerated().sorted { lhs, rhs in
            let lhsRank = recentAppIDs.firstIndex(of: lhs.element.id) ?? Int.max
            let rhsRank = recentAppIDs.firstIndex(of: rhs.element.id) ?? Int.max

            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private func activate(_ candidate: CandidateApp) {
        guard let app = NSRunningApplication(processIdentifier: candidate.pid) else {
            return
        }
        windowActivator.activate(candidate, app: app)
        record(app)
    }

    private func startAppActivationObserver() {
        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            self?.record(app)
        }
    }

    private func recordFrontmostApp() {
        if let app = NSWorkspace.shared.frontmostApplication {
            record(app)
        }
    }

    private func record(_ app: NSRunningApplication) {
        guard app.activationPolicy == .regular, let id = Self.appID(for: app) else {
            return
        }

        recentAppIDs.removeAll { $0 == id }
        recentAppIDs.insert(id, at: 0)
        if recentAppIDs.count > 50 {
            recentAppIDs.removeLast(recentAppIDs.count - 50)
        }
    }

    private static func appID(for app: NSRunningApplication) -> String? {
        if let bundleID = app.bundleIdentifier {
            return bundleID
        }
        return "pid:\(app.processIdentifier)"
    }

    private static func describe(_ rect: CGRect) -> String {
        "x=\(Int(rect.origin.x)) y=\(Int(rect.origin.y)) w=\(Int(rect.width)) h=\(Int(rect.height))"
    }
}
