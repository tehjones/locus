import AppKit
import ApplicationServices
import Carbon.HIToolbox
import LocusCore

final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    @Published var isAccessibilityTrusted = false
    @Published var isEventListeningTrusted = false
    @Published var isKeyboardInterceptorRunning = false
    @Published var shortcutStatus = "Shortcut inactive"
    @Published var canRetryShortcutActivation = false
    @Published var lastDumpSummary = "No dump yet"

    private let displayResolver = DisplayResolver()
    private let windowProvider = WindowProvider()
    private let windowActivator = WindowActivator()
    private let overlayController = SwitcherOverlayController()
    private var keyboardInterceptor: KeyboardInterceptor?
    private var appActivationObserver: NSObjectProtocol?
    private var permissionTimer: Timer?
    private var didRequestPermissionsThisSession = false
    private var eventTapStartAttempts = 0
    private var recentAppIDs: [String] = []
    private var switcherState = SwitcherStateMachine()
    private var cycleDisplay: DisplayInfo?
    private var cycleSessionID = 0
    private var cycleResetWorkItem: DispatchWorkItem?
    private var pendingActivationWorkItem: DispatchWorkItem?
    private let cycleTimeout: TimeInterval = 30.0
    private let activationDelay: TimeInterval = 0.08
    private let commandReleasePollInterval: TimeInterval = 0.016
    private let commandReleaseTimeout: TimeInterval = 0.6
    private let activationVerificationInterval: TimeInterval = 0.1
    private let activationVerificationAttempts = 8
    private let maxEventTapStartAttempts = 12

    var arePermissionsGranted: Bool {
        isAccessibilityTrusted && isEventListeningTrusted
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let didSetPolicy = NSApplication.shared.setActivationPolicy(.accessory)
        Diagnostics.log("Locus startup activationPolicy=\(Self.describe(NSRunningApplication.current.activationPolicy)) setAccessory=\(didSetPolicy)")

        refreshPermissionState()
        if !arePermissionsGranted {
            requestPermissions()
        }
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
        didRequestPermissionsThisSession = true
        eventTapStartAttempts = 0
        shortcutStatus = "Waiting for permissions..."
        canRetryShortcutActivation = false

        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        isAccessibilityTrusted = AXIsProcessTrustedWithOptions(options)
        isEventListeningTrusted = CGPreflightListenEventAccess() || CGRequestListenEventAccess()
        syncKeyboardInterceptor()
    }

    func retryShortcutActivation() {
        guard arePermissionsGranted else {
            requestPermissions()
            return
        }

        keyboardInterceptor?.stop()
        keyboardInterceptor = nil
        isKeyboardInterceptorRunning = false
        eventTapStartAttempts = 0
        canRetryShortcutActivation = false
        shortcutStatus = "Activating shortcut..."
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
        let hadPermissions = arePermissionsGranted
        isAccessibilityTrusted = AXIsProcessTrusted()
        isEventListeningTrusted = CGPreflightListenEventAccess()
        if !hadPermissions, arePermissionsGranted {
            eventTapStartAttempts = 0
        }
        syncKeyboardInterceptor()
    }

    private func syncKeyboardInterceptor() {
        guard arePermissionsGranted else {
            cancelPendingActivation()
            resetCycleSession()
            keyboardInterceptor?.stop()
            keyboardInterceptor = nil
            isKeyboardInterceptorRunning = false
            eventTapStartAttempts = 0
            canRetryShortcutActivation = false
            shortcutStatus = didRequestPermissionsThisSession ? "Waiting for permissions..." : "Shortcut inactive"
            return
        }

        guard keyboardInterceptor == nil else {
            isKeyboardInterceptorRunning = keyboardInterceptor?.isRunning == true
            shortcutStatus = isKeyboardInterceptorRunning ? "Shortcut: Cmd+Tab" : "Activating shortcut..."
            if isKeyboardInterceptorRunning {
                eventTapStartAttempts = 0
                canRetryShortcutActivation = false
            }
            return
        }

        guard eventTapStartAttempts < maxEventTapStartAttempts else {
            isKeyboardInterceptorRunning = false
            shortcutStatus = "Shortcut inactive: event tap failed"
            canRetryShortcutActivation = true
            return
        }

        eventTapStartAttempts += 1
        shortcutStatus = "Activating shortcut..."
        canRetryShortcutActivation = false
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
            eventTapStartAttempts = 0
            canRetryShortcutActivation = false
            shortcutStatus = "Shortcut: Cmd+Tab"
        } else {
            isKeyboardInterceptorRunning = false
            Diagnostics.log("Locus event tap start failed attempt=\(eventTapStartAttempts)")
            canRetryShortcutActivation = eventTapStartAttempts >= maxEventTapStartAttempts
            shortcutStatus = eventTapStartAttempts < maxEventTapStartAttempts
                ? "Activating shortcut..."
                : "Shortcut inactive: event tap failed"
        }
    }

    private func stepSwitcher(direction: SwitchDirection) {
        if !switcherState.isChoosing {
            cancelPendingActivation()
        }

        let display: DisplayInfo
        let currentID = NSWorkspace.shared.frontmostApplication.flatMap(Self.appID)

        if let sessionDisplay = cycleDisplay, switcherState.isChoosing {
            display = sessionDisplay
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
            _ = switcherState.startCycle(candidates: orderedCandidates, currentID: currentID)
            cycleDisplay = activeDisplay
            cycleSessionID += 1
            Diagnostics.log("Locus cycle start session=\(cycleSessionID) frontmost=\(Self.describe(NSWorkspace.shared.frontmostApplication)) display=\(activeDisplay.name) candidates=\(candidateSummary(switcherState.candidates))")
        }

        guard let target = switcherState.step(direction: direction, currentID: currentID) else {
            resetCycleSession()
            return
        }

        scheduleCycleReset()
        showOverlay(on: display)
        lastDumpSummary = "Selected \(target.name)"
        Diagnostics.log("Locus cycle step session=\(cycleSessionID) direction=\(Self.describe(direction)) selected=\(target.name) selectedID=\(target.id)")
    }

    private func commitSwitcher() {
        guard let target = switcherState.selectedCandidate() else {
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
        cancelPendingActivation()
        resetCycleSession()
    }

    private func hideSelectedApp() {
        guard let target = switcherState.selectedCandidate(),
              let app = NSRunningApplication(processIdentifier: target.pid) else {
            resetCycleSession()
            return
        }

        _ = app.hide()
        Diagnostics.log("Locus cycle hide session=\(cycleSessionID) target=\(target.name) targetID=\(target.id)")
        removeSelectedCandidate()
    }

    private func quitSelectedApp() {
        guard let target = switcherState.selectedCandidate(),
              let app = NSRunningApplication(processIdentifier: target.pid) else {
            resetCycleSession()
            return
        }

        _ = app.terminate()
        Diagnostics.log("Locus cycle quit session=\(cycleSessionID) target=\(target.name) targetID=\(target.id)")
        removeSelectedCandidate()
    }

    private func selectCandidate(_ id: String) {
        guard switcherState.selectCandidate(id) else {
            return
        }

        scheduleCycleReset()
        Diagnostics.log("Locus cycle mouse-select session=\(cycleSessionID) selectedID=\(id)")
        if let cycleDisplay {
            showOverlay(on: cycleDisplay)
        }
    }

    private func removeSelectedCandidate() {
        let result = switcherState.removeSelectedCandidate()
        guard result == .selectedNext, let cycleDisplay else {
            resetCycleSession()
            return
        }

        scheduleCycleReset()
        showOverlay(on: cycleDisplay)
    }

    private func showOverlay(on display: DisplayInfo) {
        overlayController.show(
            candidates: switcherState.candidates,
            selectedID: switcherState.selectedID,
            on: display,
            onSelect: { [weak self] id in
                self?.selectCandidate(id)
            },
            onCommit: { [weak self] in
                guard let self else {
                    return
                }
                self.keyboardInterceptor?.finishExternalCommit()
                self.commitSwitcher()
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
        let generation = switcherState.beginActivation()
        let deadline = Date().addingTimeInterval(commandReleaseTimeout)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.switcherState.isCurrentActivation(generation) else {
                return
            }
            self.activateWhenCommandIsReleased(target, generation: generation, deadline: deadline)
        }
        pendingActivationWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + activationDelay, execute: work)
    }

    private func activateWhenCommandIsReleased(_ target: CandidateApp, generation: Int, deadline: Date) {
        guard switcherState.isCurrentActivation(generation) else {
            return
        }

        if Self.isCommandDown, Date() < deadline {
            DispatchQueue.main.asyncAfter(deadline: .now() + commandReleasePollInterval) { [weak self] in
                self?.activateWhenCommandIsReleased(target, generation: generation, deadline: deadline)
            }
            return
        }

        pendingActivationWorkItem = nil
        guard switcherState.markActivating(generation: generation) else {
            return
        }
        activate(target, generation: generation, useAllWindows: false)
    }

    private func cancelPendingActivation() {
        switcherState.cancelActivation()
        pendingActivationWorkItem?.cancel()
        pendingActivationWorkItem = nil
    }

    private func resetCycleSession() {
        cycleResetWorkItem?.cancel()
        cycleResetWorkItem = nil
        overlayController.hide()
        switcherState.resetCycle()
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
        SwitcherStateMachine.ordered(candidates, recentIDs: recentAppIDs)
    }

    private func activate(_ candidate: CandidateApp, generation: Int, useAllWindows: Bool) {
        guard switcherState.isCurrentActivation(generation) else {
            return
        }

        guard let app = NSRunningApplication(processIdentifier: candidate.pid) else {
            lastDumpSummary = "Switch failed: \(candidate.name)"
            _ = switcherState.finishActivation(generation: generation)
            Diagnostics.log("Locus activation failed target=\(candidate.name) reason=missing-process expectedPID=\(candidate.pid)")
            return
        }
        let before = NSWorkspace.shared.frontmostApplication
        let commandDown = Self.isCommandDown
        let secureInput = IsSecureEventInputEnabled()
        let result = windowActivator.activate(candidate, app: app, activateAllWindows: useAllWindows)
        let immediate = NSWorkspace.shared.frontmostApplication
        Diagnostics.log("Locus activation target=\(candidate.name) targetID=\(candidate.id) allWindows=\(useAllWindows) locusPolicy=\(Self.describe(NSRunningApplication.current.activationPolicy)) commandDown=\(commandDown) secureInput=\(secureInput) matchedAX=\(result.matchedAXWindow) focusBefore=\(result.focusedBeforeActivation) unhide=\(result.appUnhidden) axFrontmost=\(result.axFrontmost) axFocusedApp=\(result.axFocusedApplication) activate=\(result.appActivated) focusAfter=\(result.focusedAfterActivation) frontmostBefore=\(Self.describe(before)) frontmostImmediate=\(Self.describe(immediate))")
        verifyActivation(candidate, app: app, generation: generation, remainingAttempts: activationVerificationAttempts, canRetryWithAllWindows: !useAllWindows)
        if !result.didTargetWindow {
            Diagnostics.log("Locus: no focused AX window match for \(candidate.name)")
        }
    }

    private func verifyActivation(
        _ candidate: CandidateApp,
        app: NSRunningApplication,
        generation: Int,
        remainingAttempts: Int,
        canRetryWithAllWindows: Bool
    ) {
        guard switcherState.isCurrentActivation(generation) else {
            return
        }

        let after = NSWorkspace.shared.frontmostApplication
        Diagnostics.log("Locus activation check target=\(candidate.name) remaining=\(remainingAttempts) frontmost=\(Self.describe(after))")
        if after?.processIdentifier == candidate.pid {
            _ = switcherState.finishActivation(generation: generation)
            record(app)
            lastDumpSummary = "Switched to \(candidate.name)"
            return
        }

        if remainingAttempts > 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + activationVerificationInterval) { [weak self] in
                self?.verifyActivation(
                    candidate,
                    app: app,
                    generation: generation,
                    remainingAttempts: remainingAttempts - 1,
                    canRetryWithAllWindows: canRetryWithAllWindows
                )
            }
            return
        }

        if canRetryWithAllWindows && !Self.isCommandDown {
            Diagnostics.log("Locus activation retry target=\(candidate.name) mode=allWindows")
            activate(candidate, generation: generation, useAllWindows: true)
            return
        }

        lastDumpSummary = "Switch failed: \(candidate.name)"
        _ = switcherState.finishActivation(generation: generation)
        Diagnostics.log("Locus activation failed target=\(candidate.name) expectedPID=\(candidate.pid)")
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

    private static var isCommandDown: Bool {
        CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand)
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
