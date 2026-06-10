import AppKit
import ApplicationServices
import Carbon.HIToolbox

final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    @Published var isAccessibilityTrusted = false
    @Published var isEventListeningTrusted = false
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
    private var cycleDisplay: DisplayInfo?
    private var cycleSessionID = 0
    private var cycleResetWorkItem: DispatchWorkItem?
    private var pendingActivationWorkItem: DispatchWorkItem?
    private var activationGeneration = 0
    private let cycleTimeout: TimeInterval = 30.0
    private let activationDelay: TimeInterval = 0.08

    var arePermissionsGranted: Bool {
        isAccessibilityTrusted && isEventListeningTrusted
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let didSetPolicy = NSApplication.shared.setActivationPolicy(.accessory)
        Diagnostics.log("Locus startup activationPolicy=\(Self.describe(NSRunningApplication.current.activationPolicy)) setAccessory=\(didSetPolicy)")

        refreshPermissionState()
        requestPermissions()
        recordFrontmostApp()
        startAppActivationObserver()

        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshPermissionState()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        cancelPendingActivation()
        resetCycleSession()
        keyboardInterceptor?.stop()
        if let appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appActivationObserver)
        }
    }

    func requestPermissions() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        isAccessibilityTrusted = AXIsProcessTrustedWithOptions(options)
        isEventListeningTrusted = CGPreflightListenEventAccess() || CGRequestListenEventAccess()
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

    private func refreshPermissionState() {
        isAccessibilityTrusted = AXIsProcessTrusted()
        isEventListeningTrusted = CGPreflightListenEventAccess()
        syncKeyboardInterceptor()
    }

    private func syncKeyboardInterceptor() {
        guard arePermissionsGranted else {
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
            },
            onHide: { [weak self] in
                self?.hideSelectedApp()
            },
            onQuit: { [weak self] in
                self?.quitSelectedApp()
            }
        )
        if interceptor.start() {
            keyboardInterceptor = interceptor
            isKeyboardInterceptorRunning = true
        } else {
            isKeyboardInterceptorRunning = false
            lastDumpSummary = "Shortcut inactive: event tap failed"
        }
    }

    private func stepSwitcher(direction: SwitchDirection) {
        if cycleDisplay == nil || cycleCandidates.isEmpty {
            cancelPendingActivation()
        }

        let display: DisplayInfo
        let activeCandidates: [CandidateApp]
        let currentID = NSWorkspace.shared.frontmostApplication.flatMap(Self.appID)

        if let sessionDisplay = cycleDisplay, !cycleCandidates.isEmpty {
            display = sessionDisplay
            activeCandidates = cycleCandidates
        } else {
            guard let (activeDisplay, candidates) = currentCandidates() else {
                Diagnostics.log("Locus: no candidate display found")
                return
            }

            let orderedCandidates = ordered(candidates)
            guard orderedCandidates.count > 1 else {
                Diagnostics.log("Locus: not enough candidates to switch")
                resetCycleSession()
                return
            }

            display = activeDisplay
            activeCandidates = candidatesForCycle(orderedCandidates, currentID: currentID)
            cycleDisplay = activeDisplay
            cycleSessionID += 1
            Diagnostics.log("Locus cycle start session=\(cycleSessionID) frontmost=\(Self.describe(NSWorkspace.shared.frontmostApplication)) display=\(activeDisplay.name) candidates=\(candidateSummary(activeCandidates))")
        }

        let selectedID = cycleSelectedID ?? currentID
        let selectedIndex = selectedID.flatMap { id in
            activeCandidates.firstIndex { $0.id == id }
        }

        let targetIndex: Int
        switch direction {
        case .forward:
            targetIndex = selectedIndex.map { ($0 + 1) % activeCandidates.count } ?? 0
        case .backward:
            targetIndex = selectedIndex.map { ($0 - 1 + activeCandidates.count) % activeCandidates.count } ?? activeCandidates.count - 1
        }

        let target = activeCandidates[targetIndex]
        cycleSelectedID = target.id
        scheduleCycleReset()
        showOverlay(on: display)
        lastDumpSummary = "Selected \(target.name)"
        Diagnostics.log("Locus cycle step session=\(cycleSessionID) direction=\(Self.describe(direction)) selected=\(target.name) selectedID=\(target.id)")
    }

    private func commitSwitcher() {
        guard let target = selectedCandidate() else {
            Diagnostics.log("Locus cycle commit session=\(cycleSessionID) target=nil")
            resetCycleSession()
            return
        }

        Diagnostics.log("Locus cycle commit session=\(cycleSessionID) target=\(target.name) targetID=\(target.id) frontmostBefore=\(Self.describe(NSWorkspace.shared.frontmostApplication))")
        lastDumpSummary = "Switching to \(target.name)"
        resetCycleSession()
        scheduleActivation(target)
    }

    private func cancelSwitcher() {
        Diagnostics.log("Locus cycle cancel session=\(cycleSessionID)")
        resetCycleSession()
    }

    private func hideSelectedApp() {
        guard let target = selectedCandidate(),
              let app = NSRunningApplication(processIdentifier: target.pid) else {
            resetCycleSession()
            return
        }

        _ = app.hide()
        Diagnostics.log("Locus cycle hide session=\(cycleSessionID) target=\(target.name) targetID=\(target.id)")
        removeSelectedCandidate()
    }

    private func quitSelectedApp() {
        guard let target = selectedCandidate(),
              let app = NSRunningApplication(processIdentifier: target.pid) else {
            resetCycleSession()
            return
        }

        _ = app.terminate()
        Diagnostics.log("Locus cycle quit session=\(cycleSessionID) target=\(target.name) targetID=\(target.id)")
        removeSelectedCandidate()
    }

    private func selectCandidate(_ id: String) {
        guard cycleCandidates.contains(where: { $0.id == id }) else {
            return
        }

        cycleSelectedID = id
        scheduleCycleReset()
        Diagnostics.log("Locus cycle mouse-select session=\(cycleSessionID) selectedID=\(id)")
        if let cycleDisplay {
            showOverlay(on: cycleDisplay)
        }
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

    private func selectedCandidate() -> CandidateApp? {
        guard let selectedID = cycleSelectedID else {
            return nil
        }
        return cycleCandidates.first { $0.id == selectedID }
    }

    private func removeSelectedCandidate() {
        guard let selectedID = cycleSelectedID,
              let removedIndex = cycleCandidates.firstIndex(where: { $0.id == selectedID }) else {
            resetCycleSession()
            return
        }

        cycleCandidates.remove(at: removedIndex)
        cycleCandidateIDs = cycleCandidates.map(\.id)

        guard cycleCandidates.count > 1, let cycleDisplay else {
            resetCycleSession()
            return
        }

        let nextIndex = min(removedIndex, cycleCandidates.count - 1)
        cycleSelectedID = cycleCandidates[nextIndex].id
        scheduleCycleReset()
        showOverlay(on: cycleDisplay)
    }

    private func showOverlay(on display: DisplayInfo) {
        overlayController.show(
            candidates: cycleCandidates,
            selectedID: cycleSelectedID,
            on: display,
            onSelect: { [weak self] id in
                self?.selectCandidate(id)
            },
            onCommit: { [weak self] in
                self?.commitSwitcher()
            }
        )
    }

    private func scheduleCycleReset() {
        cycleResetWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.resetCycleSession()
        }
        cycleResetWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + cycleTimeout, execute: work)
    }

    private func scheduleActivation(_ target: CandidateApp) {
        cancelPendingActivation()
        activationGeneration += 1
        let generation = activationGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.activationGeneration == generation else {
                return
            }
            self.pendingActivationWorkItem = nil
            self.activate(target, generation: generation)
        }
        pendingActivationWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + activationDelay, execute: work)
    }

    private func cancelPendingActivation() {
        activationGeneration += 1
        pendingActivationWorkItem?.cancel()
        pendingActivationWorkItem = nil
    }

    private func resetCycleSession() {
        cycleResetWorkItem?.cancel()
        cycleResetWorkItem = nil
        overlayController.hide()
        cycleCandidates = []
        cycleCandidateIDs = []
        cycleSelectedID = nil
        cycleDisplay = nil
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

    private func activate(_ candidate: CandidateApp, generation: Int) {
        guard let app = NSRunningApplication(processIdentifier: candidate.pid) else {
            return
        }
        let before = NSWorkspace.shared.frontmostApplication
        let commandDown = CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand)
        let secureInput = IsSecureEventInputEnabled()
        let result = windowActivator.activate(candidate, app: app)
        let immediate = NSWorkspace.shared.frontmostApplication
        Diagnostics.log("Locus activation target=\(candidate.name) targetID=\(candidate.id) locusPolicy=\(Self.describe(NSRunningApplication.current.activationPolicy)) commandDown=\(commandDown) secureInput=\(secureInput) matchedAX=\(result.matchedAXWindow) focusBefore=\(result.focusedBeforeActivation) unhide=\(result.appUnhidden) axFrontmost=\(result.axFrontmost) axFocusedApp=\(result.axFocusedApplication) activate=\(result.appActivated) focusAfter=\(result.focusedAfterActivation) frontmostBefore=\(Self.describe(before)) frontmostImmediate=\(Self.describe(immediate))")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.activationGeneration == generation else {
                return
            }
            let after = NSWorkspace.shared.frontmostApplication
            Diagnostics.log("Locus activation after target=\(candidate.name) frontmostAfter=\(Self.describe(after))")
            if after?.processIdentifier == candidate.pid {
                self.record(app)
                self.lastDumpSummary = "Switched to \(candidate.name)"
            } else {
                self.lastDumpSummary = "Switch failed: \(candidate.name)"
                Diagnostics.log("Locus activation failed target=\(candidate.name) expectedPID=\(candidate.pid)")
            }
        }
        if !result.didTargetWindow {
            Diagnostics.log("Locus: no focused AX window match for \(candidate.name)")
        }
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

    private static func describe(_ app: NSRunningApplication?) -> String {
        guard let app else {
            return "nil"
        }

        return "\(app.localizedName ?? "unknown") pid=\(app.processIdentifier) bundle=\(app.bundleIdentifier ?? "nil")"
    }

    private static func describe(_ direction: SwitchDirection) -> String {
        switch direction {
        case .forward:
            return "forward"
        case .backward:
            return "backward"
        }
    }

    private static func describe(_ policy: NSApplication.ActivationPolicy) -> String {
        switch policy {
        case .regular:
            return "regular"
        case .accessory:
            return "accessory"
        case .prohibited:
            return "prohibited"
        @unknown default:
            return "unknown(\(policy.rawValue))"
        }
    }

    private func candidateSummary(_ candidates: [CandidateApp]) -> String {
        candidates.map { "\($0.name)[\($0.id)]" }.joined(separator: " | ")
    }
}
