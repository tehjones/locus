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
    private var appDeactivationObserver: NSObjectProtocol?
    private var permissionTimer: Timer?
    private var pendingShortcutRelaunchWorkItem: DispatchWorkItem?
    private var shortcutRelaunchStatus: String?
    private var didObservePermissionSettings = false
    private var isShortcutRelaunching = false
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
    private let shortcutRelaunchPollInterval: TimeInterval = 0.5
    private let eventTapRelaunchDelay: TimeInterval = 1.5
    private let shortcutAutoRelaunchKey = "didAutoRelaunchForShortcutActivation"

    private enum ShortcutRelaunchReason {
        case permissionRequest
        case permissionSettings
        case eventTapFailure
    }

    var arePermissionsGranted: Bool {
        isAccessibilityTrusted && isEventListeningTrusted
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let didSetPolicy = NSApplication.shared.setActivationPolicy(.accessory)
        Diagnostics.log("Locus startup activationPolicy=\(Self.describe(NSRunningApplication.current.activationPolicy)) setAccessory=\(didSetPolicy)")

        refreshPermissionState()
        Diagnostics.permission("startup \(runtimeSummary) accessibility=\(isAccessibilityTrusted) inputMonitoring=\(isEventListeningTrusted)")
        if !arePermissionsGranted {
            requestPermissions(resetAutoRelaunchGuard: false)
        }
        recordFrontmostApp()
        startAppActivationObserver()

        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshPermissionState()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        pendingShortcutRelaunchWorkItem?.cancel()
        cancelPendingActivation()
        resetCycleSession()
        keyboardInterceptor?.stop()
        if let appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appActivationObserver)
        }
        if let appDeactivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appDeactivationObserver)
        }
    }

    func requestPermissions() {
        requestPermissions(resetAutoRelaunchGuard: true)
    }

    private func requestPermissions(resetAutoRelaunchGuard: Bool) {
        if resetAutoRelaunchGuard {
            UserDefaults.standard.set(false, forKey: shortcutAutoRelaunchKey)
        }

        didRequestPermissionsThisSession = true
        eventTapStartAttempts = 0
        shortcutStatus = missingPermissionStatus
        canRetryShortcutActivation = false

        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        isAccessibilityTrusted = AXIsProcessTrustedWithOptions(options)
        isEventListeningTrusted = CGPreflightListenEventAccess() || CGRequestListenEventAccess()
        Diagnostics.permission("request-permissions resetGuard=\(resetAutoRelaunchGuard) accessibility=\(isAccessibilityTrusted) inputMonitoring=\(isEventListeningTrusted) \(runtimeSummary)")
        syncKeyboardInterceptor()
        scheduleShortcutAutoRelaunchIfNeeded(reason: .permissionRequest)
    }

    func openAccessibilitySettings() {
        Diagnostics.permission("open-settings target=accessibility \(runtimeSummary)")
        openPrivacySettings(anchor: "Privacy_Accessibility")
        UserDefaults.standard.set(false, forKey: shortcutAutoRelaunchKey)
        scheduleShortcutAutoRelaunchIfNeeded(reason: .permissionSettings)
    }

    func openInputMonitoringSettings() {
        Diagnostics.permission("open-settings target=input-monitoring \(runtimeSummary)")
        openPrivacySettings(anchor: "Privacy_ListenEvent")
        UserDefaults.standard.set(false, forKey: shortcutAutoRelaunchKey)
        scheduleShortcutAutoRelaunchIfNeeded(reason: .permissionSettings)
    }

    func retryShortcutActivation() {
        guard arePermissionsGranted else {
            Diagnostics.permission("retry-shortcut while-permissions-missing accessibility=\(isAccessibilityTrusted) inputMonitoring=\(isEventListeningTrusted)")
            requestPermissions()
            return
        }

        Diagnostics.permission("retry-shortcut \(runtimeSummary)")
        UserDefaults.standard.set(false, forKey: shortcutAutoRelaunchKey)
        cancelShortcutAutoRelaunch()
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
            shortcutStatus = shortcutRelaunchStatus
                ?? (didRequestPermissionsThisSession ? missingPermissionStatus : "Shortcut inactive")
            return
        }

        guard keyboardInterceptor == nil else {
            isKeyboardInterceptorRunning = keyboardInterceptor?.isRunning == true
            shortcutStatus = isKeyboardInterceptorRunning ? "Shortcut: Cmd+Tab" : "Activating shortcut..."
            if isKeyboardInterceptorRunning {
                eventTapStartAttempts = 0
                canRetryShortcutActivation = false
                cancelShortcutAutoRelaunch()
                UserDefaults.standard.set(false, forKey: shortcutAutoRelaunchKey)
            }
            return
        }

        guard eventTapStartAttempts < maxEventTapStartAttempts else {
            isKeyboardInterceptorRunning = false
            if scheduleShortcutAutoRelaunchIfNeeded(reason: .eventTapFailure) {
                canRetryShortcutActivation = false
            } else {
                shortcutStatus = "Shortcut inactive: event tap failed"
                canRetryShortcutActivation = true
            }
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
            cancelShortcutAutoRelaunch()
            UserDefaults.standard.set(false, forKey: shortcutAutoRelaunchKey)
            shortcutStatus = "Shortcut: Cmd+Tab"
        } else {
            isKeyboardInterceptorRunning = false
            Diagnostics.log("Locus event tap start failed attempt=\(eventTapStartAttempts)")
            if eventTapStartAttempts >= maxEventTapStartAttempts {
                if scheduleShortcutAutoRelaunchIfNeeded(reason: .eventTapFailure) {
                    canRetryShortcutActivation = false
                } else {
                    canRetryShortcutActivation = true
                    shortcutStatus = "Shortcut inactive: event tap failed"
                }
            } else {
                canRetryShortcutActivation = false
                shortcutStatus = "Activating shortcut..."
            }
        }
    }

    @discardableResult
    private func scheduleShortcutAutoRelaunchIfNeeded(reason: ShortcutRelaunchReason) -> Bool {
        if pendingShortcutRelaunchWorkItem != nil {
            if reason == .permissionSettings {
                didObservePermissionSettings = didObservePermissionSettings || Self.isSystemSettingsFrontmost
                shortcutRelaunchStatus = "Will reopen after settings close"
                Diagnostics.permission("shortcut-relaunch already-pending reason=\(reason) observedSettings=\(didObservePermissionSettings)")
            }
            return true
        }

        guard canAutoRelaunchShortcut(ignoringGuard: reason != .eventTapFailure) else {
            Diagnostics.permission("shortcut-relaunch not-armed reason=\(reason) appBundle=\(isAppBundleRuntime) keyboardRunning=\(isKeyboardInterceptorRunning) relaunching=\(isShortcutRelaunching) guarded=\(UserDefaults.standard.bool(forKey: shortcutAutoRelaunchKey))")
            return false
        }

        Diagnostics.permission("shortcut-relaunch armed reason=\(reason) frontmost=\(Self.describe(NSWorkspace.shared.frontmostApplication)) \(runtimeSummary)")
        switch reason {
        case .permissionRequest:
            didObservePermissionSettings = Self.isSystemSettingsFrontmost
            shortcutRelaunchStatus = "Waiting for permissions..."
            schedulePermissionSettingsRelaunchCheck()
        case .permissionSettings:
            didObservePermissionSettings = Self.isSystemSettingsFrontmost
            shortcutRelaunchStatus = "Will reopen after settings close"
            schedulePermissionSettingsRelaunchCheck()
        case .eventTapFailure:
            didObservePermissionSettings = false
            shortcutRelaunchStatus = "Reopening to activate shortcut..."
            scheduleShortcutRelaunch(after: eventTapRelaunchDelay, setsGuard: true)
        }

        return true
    }

    private func schedulePermissionSettingsRelaunchCheck() {
        let work = DispatchWorkItem { [weak self] in
            self?.checkPermissionSettingsRelaunch()
        }
        pendingShortcutRelaunchWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + shortcutRelaunchPollInterval, execute: work)
    }

    private func checkPermissionSettingsRelaunch() {
        pendingShortcutRelaunchWorkItem = nil
        guard canAutoRelaunchShortcut(ignoringGuard: true) else {
            shortcutRelaunchStatus = nil
            Diagnostics.permission("settings-relaunch cancelled appBundle=\(isAppBundleRuntime) keyboardRunning=\(isKeyboardInterceptorRunning) relaunching=\(isShortcutRelaunching)")
            return
        }

        if Self.isSystemSettingsFrontmost {
            didObservePermissionSettings = true
            shortcutRelaunchStatus = "Will reopen after settings close"
            Diagnostics.permission("settings-observed frontmost=\(Self.describe(NSWorkspace.shared.frontmostApplication))")
            schedulePermissionSettingsRelaunchCheck()
            return
        }

        if didObservePermissionSettings {
            schedulePermissionSettingsClosedRelaunch(reason: "poll")
            return
        }

        schedulePermissionSettingsRelaunchCheck()
    }

    private func schedulePermissionSettingsClosedRelaunch(reason: String) {
        guard canAutoRelaunchShortcut(ignoringGuard: true) else {
            return
        }

        pendingShortcutRelaunchWorkItem?.cancel()
        pendingShortcutRelaunchWorkItem = nil
        shortcutRelaunchStatus = "Reopening to activate shortcut..."
        Diagnostics.permission("settings-closed-relaunch reason=\(reason) frontmost=\(Self.describe(NSWorkspace.shared.frontmostApplication))")
        scheduleShortcutRelaunch(after: 0.3, setsGuard: false)
    }

    private func scheduleShortcutRelaunch(after delay: TimeInterval, setsGuard: Bool) {
        let work = DispatchWorkItem { [weak self] in
            self?.relaunchToApplyPermissions(setsGuard: setsGuard)
        }
        pendingShortcutRelaunchWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelShortcutAutoRelaunch() {
        pendingShortcutRelaunchWorkItem?.cancel()
        pendingShortcutRelaunchWorkItem = nil
        shortcutRelaunchStatus = nil
        didObservePermissionSettings = false
    }

    private func relaunchToApplyPermissions(setsGuard: Bool) {
        pendingShortcutRelaunchWorkItem = nil
        guard canAutoRelaunchShortcut(ignoringGuard: !setsGuard) else {
            shortcutRelaunchStatus = nil
            Diagnostics.permission("relaunch skipped setsGuard=\(setsGuard) appBundle=\(isAppBundleRuntime) keyboardRunning=\(isKeyboardInterceptorRunning) relaunching=\(isShortcutRelaunching)")
            return
        }

        if setsGuard {
            UserDefaults.standard.set(true, forKey: shortcutAutoRelaunchKey)
        }
        shortcutRelaunchStatus = "Reopening to activate shortcut..."
        shortcutStatus = shortcutRelaunchStatus ?? "Reopening..."
        isShortcutRelaunching = true
        Diagnostics.permission("relaunch attempt setsGuard=\(setsGuard) bundleURL=\(Bundle.main.bundleURL.path)")

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { [weak self] app, error in
            DispatchQueue.main.async {
                guard let self else {
                    return
                }

                if let error {
                    Diagnostics.permission("relaunch failed error=\(error)")
                    self.isShortcutRelaunching = false
                    self.shortcutStatus = "Shortcut inactive: relaunch failed"
                    self.shortcutRelaunchStatus = nil
                    self.canRetryShortcutActivation = true
                    return
                }

                Diagnostics.permission("relaunch launched newPID=\(app?.processIdentifier ?? -1)")
                NSApplication.shared.terminate(nil)
            }
        }
    }

    private func canAutoRelaunchShortcut(ignoringGuard: Bool) -> Bool {
        isAppBundleRuntime
            && !isKeyboardInterceptorRunning
            && !isShortcutRelaunching
            && (ignoringGuard || !UserDefaults.standard.bool(forKey: shortcutAutoRelaunchKey))
    }

    private var isAppBundleRuntime: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    private var missingPermissionStatus: String {
        switch (isAccessibilityTrusted, isEventListeningTrusted) {
        case (false, false):
            return "Grant Accessibility and Input Monitoring"
        case (false, true):
            return "Grant Accessibility permission"
        case (true, false):
            return "Grant Input Monitoring permission"
        case (true, true):
            return "Waiting for permissions..."
        }
    }

    private func openPrivacySettings(anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private static var isSystemSettingsFrontmost: Bool {
        guard let frontmostApplication = NSWorkspace.shared.frontmostApplication else {
            return false
        }

        return isSystemSettings(frontmostApplication)
    }

    private static func isSystemSettings(_ app: NSRunningApplication) -> Bool {
        app.bundleIdentifier == "com.apple.systempreferences"
            || app.bundleIdentifier == "com.apple.SystemSettings"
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
            self?.recordPermissionSettingsActivation(app)
        }

        appDeactivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            self?.recordPermissionSettingsDeactivation(app)
        }
    }

    private func recordPermissionSettingsActivation(_ app: NSRunningApplication) {
        guard Self.isSystemSettings(app) else {
            return
        }

        didObservePermissionSettings = true
        if pendingShortcutRelaunchWorkItem != nil {
            shortcutRelaunchStatus = "Will reopen after settings close"
        }
        Diagnostics.permission("settings-activated app=\(Self.describe(app))")
    }

    private func recordPermissionSettingsDeactivation(_ app: NSRunningApplication) {
        guard Self.isSystemSettings(app), didObservePermissionSettings else {
            return
        }

        Diagnostics.permission("settings-deactivated app=\(Self.describe(app))")
        schedulePermissionSettingsClosedRelaunch(reason: "workspace-deactivate")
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

    private var runtimeSummary: String {
        let shortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "debug"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev"
        return "version=\(shortVersion) build=\(build) pid=\(ProcessInfo.processInfo.processIdentifier) bundleURL=\(Bundle.main.bundleURL.path)"
    }

    private func candidateSummary(_ candidates: [CandidateApp]) -> String {
        candidates.map { "\($0.name)[\($0.id)]" }.joined(separator: " | ")
    }
}
