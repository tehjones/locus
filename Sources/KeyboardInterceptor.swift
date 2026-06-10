import ApplicationServices
import CoreGraphics
import Foundation

enum SwitchDirection {
    case forward
    case backward
}

final class KeyboardInterceptor {
    private static let tabKeyCode: CGKeyCode = 0x30
    private static let escapeKeyCode: CGKeyCode = 0x35

    private let onStep: (SwitchDirection) -> Void
    private let onCommit: () -> Void
    private let onCancel: () -> Void
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var retainedSelf: Unmanaged<KeyboardInterceptor>?
    private var isSwitching = false
    private(set) var isRunning = false

    init(
        onStep: @escaping (SwitchDirection) -> Void,
        onCommit: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.onStep = onStep
        self.onCommit = onCommit
        self.onCancel = onCancel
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

        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        isRunning = true
        return true
    }

    func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        retainedSelf?.release()
        retainedSelf = nil
        isRunning = false
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            isSwitching = false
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
        if type == .keyUp, isSwitching, keyCode == Self.tabKeyCode {
            return nil
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        if isSwitching, keyCode == Self.escapeKeyCode {
            isSwitching = false
            DispatchQueue.main.async { [onCancel] in
                onCancel()
            }
            return nil
        }

        guard keyCode == Self.tabKeyCode else {
            return isSwitching ? nil : Unmanaged.passUnretained(event)
        }

        let flags = event.flags
        guard flags.contains(.maskCommand),
              flags.contains(.maskAlternate),
              !flags.contains(.maskControl) else {
            return isSwitching ? nil : Unmanaged.passUnretained(event)
        }

        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if !isRepeat {
            let direction: SwitchDirection = flags.contains(.maskShift) ? .backward : .forward
            isSwitching = true
            DispatchQueue.main.async { [onStep] in
                onStep(direction)
            }
        }

        return nil
    }

    private func handleFlagsChanged(event: CGEvent) -> Unmanaged<CGEvent>? {
        guard isSwitching else {
            return Unmanaged.passUnretained(event)
        }

        let flags = event.flags
        if !flags.contains(.maskCommand) || !flags.contains(.maskAlternate) {
            isSwitching = false
            DispatchQueue.main.async { [onCommit] in
                onCommit()
            }
        }

        return Unmanaged.passUnretained(event)
    }
}
