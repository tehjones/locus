import ApplicationServices
import CoreGraphics
import Foundation
import LocusCore

final class KeyboardInterceptor {
    private static let tabKeyCode: CGKeyCode = 0x30
    private static let escapeKeyCode: CGKeyCode = 0x35
    private static let hKeyCode: CGKeyCode = 0x04
    private static let qKeyCode: CGKeyCode = 0x0C
    private static let leftArrowKeyCode: CGKeyCode = 0x7B
    private static let rightArrowKeyCode: CGKeyCode = 0x7C
    private static let consumedDuringSwitch: Set<CGKeyCode> = [
        tabKeyCode,
        escapeKeyCode,
        hKeyCode,
        qKeyCode,
        leftArrowKeyCode,
        rightArrowKeyCode,
    ]

    private let onStep: (SwitchDirection) -> Void
    private let onCommit: () -> Void
    private let onCancel: () -> Void
    private let onHide: () -> Void
    private let onQuit: () -> Void
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var runLoop: CFRunLoop?
    private var retainedSelf: Unmanaged<KeyboardInterceptor>?
    private var commandReleaseMonitor: DispatchSourceTimer?
    private var isSwitching = false
    private(set) var isRunning = false

    init(
        onStep: @escaping (SwitchDirection) -> Void,
        onCommit: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onHide: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.onStep = onStep
        self.onCommit = onCommit
        self.onCancel = onCancel
        self.onHide = onHide
        self.onQuit = onQuit
    }

    deinit {
        stop()
    }

    func start() -> Bool {
        guard !isRunning else { return true }

        let eventMask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        let retained = Unmanaged.passRetained(self)
        retainedSelf = retained

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                let interceptor = Unmanaged<KeyboardInterceptor>.fromOpaque(refcon!).takeUnretainedValue()
                return interceptor.handle(type: type, event: event)
            },
            userInfo: retained.toOpaque()
        ) else {
            retained.release()
            retainedSelf = nil
            isRunning = false
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            retained.release()
            retainedSelf = nil
            isRunning = false
            return false
        }

        let currentRunLoop = CFRunLoopGetCurrent()
        eventTap = tap
        runLoopSource = source
        runLoop = currentRunLoop
        CFRunLoopAddSource(currentRunLoop, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        isRunning = true
        return true
    }

    func stop() {
        stopCommandReleaseMonitor()
        if let runLoopSource, let runLoop {
            CFRunLoopRemoveSource(runLoop, runLoopSource, .commonModes)
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        eventTap = nil
        runLoopSource = nil
        runLoop = nil
        retainedSelf?.release()
        retainedSelf = nil
        isRunning = false
    }

    func finishExternalCommit() {
        guard isSwitching else {
            return
        }

        isSwitching = false
        stopCommandReleaseMonitor()
        Diagnostics.log("Locus key external commit")
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let wasSwitching = isSwitching
            isSwitching = false
            stopCommandReleaseMonitor()
            if wasSwitching {
                Diagnostics.log("Locus key cancel reason=tapDisabled")
                DispatchQueue.main.async { [onCancel] in
                    onCancel()
                }
            }
            if AXIsProcessTrusted(), let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .flagsChanged {
            return handleFlagsChanged(event: event)
        }

        guard type == .keyDown || type == .keyUp else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        if type == .keyUp, isSwitching, Self.consumedDuringSwitch.contains(keyCode) {
            return nil
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        if isSwitching, keyCode == Self.escapeKeyCode {
            cancelSwitching()
            return nil
        }

        if isSwitching, keyCode == Self.hKeyCode {
            if !isRepeat {
                DispatchQueue.main.async { [onHide] in
                    onHide()
                }
            }
            return nil
        }

        if isSwitching, keyCode == Self.qKeyCode {
            if !isRepeat {
                DispatchQueue.main.async { [onQuit] in
                    onQuit()
                }
            }
            return nil
        }

        if isSwitching, keyCode == Self.leftArrowKeyCode {
            DispatchQueue.main.async { [onStep] in
                onStep(.backward)
            }
            return nil
        }

        if isSwitching, keyCode == Self.rightArrowKeyCode {
            DispatchQueue.main.async { [onStep] in
                onStep(.forward)
            }
            return nil
        }

        guard keyCode == Self.tabKeyCode else {
            return isSwitching ? nil : Unmanaged.passUnretained(event)
        }

        let flags = event.flags
        guard flags.contains(.maskCommand),
              !flags.contains(.maskAlternate),
              !flags.contains(.maskControl) else {
            return isSwitching ? nil : Unmanaged.passUnretained(event)
        }

        let direction: SwitchDirection = flags.contains(.maskShift) ? .backward : .forward
        beginSwitching()
        DispatchQueue.main.async { [onStep] in
            onStep(direction)
        }

        return nil
    }

    private func handleFlagsChanged(event: CGEvent) -> Unmanaged<CGEvent>? {
        guard isSwitching else {
            return Unmanaged.passUnretained(event)
        }

        let flags = event.flags
        if !flags.contains(.maskCommand) {
            commitSwitching(reason: "flagsChanged")
        }

        return Unmanaged.passUnretained(event)
    }

    private func beginSwitching() {
        let wasSwitching = isSwitching
        isSwitching = true
        startCommandReleaseMonitor()
        if !wasSwitching {
            Diagnostics.log("Locus key switching began")
        }
    }

    private func cancelSwitching() {
        isSwitching = false
        stopCommandReleaseMonitor()
        Diagnostics.log("Locus key cancel")
        DispatchQueue.main.async { [onCancel] in
            onCancel()
        }
    }

    private func commitSwitching(reason: String) {
        guard isSwitching else {
            return
        }

        isSwitching = false
        stopCommandReleaseMonitor()
        Diagnostics.log("Locus key commit reason=\(reason)")
        DispatchQueue.main.async { [onCommit] in
            onCommit()
        }
    }

    private func startCommandReleaseMonitor() {
        guard commandReleaseMonitor == nil else {
            return
        }

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.01, repeating: 0.01, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            guard let self, self.isSwitching else {
                return
            }

            let flags = CGEventSource.flagsState(.combinedSessionState)
            if !flags.contains(.maskCommand) {
                self.commitSwitching(reason: "monitor")
            }
        }
        commandReleaseMonitor = timer
        timer.resume()
    }

    private func stopCommandReleaseMonitor() {
        commandReleaseMonitor?.cancel()
        commandReleaseMonitor = nil
    }
}
