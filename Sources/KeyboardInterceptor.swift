import ApplicationServices
import CoreGraphics
import Foundation

enum SwitchDirection {
    case forward
    case backward
}

final class KeyboardInterceptor {
    private static let tabKeyCode: CGKeyCode = 0x30

    private let onSwitch: (SwitchDirection) -> Void
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var retainedSelf: Unmanaged<KeyboardInterceptor>?
    private(set) var isRunning = false

    init(onSwitch: @escaping (SwitchDirection) -> Void) {
        self.onSwitch = onSwitch
    }

    deinit {
        stop()
    }

    func start() -> Bool {
        guard !isRunning else { return true }

        let eventMask: CGEventMask = 1 << CGEventType.keyDown.rawValue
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
            if AXIsProcessTrusted(), let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        guard keyCode == Self.tabKeyCode else {
            return Unmanaged.passUnretained(event)
        }

        let flags = event.flags
        guard flags.contains(.maskCommand),
              flags.contains(.maskAlternate),
              !flags.contains(.maskControl) else {
            return Unmanaged.passUnretained(event)
        }

        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if !isRepeat {
            let direction: SwitchDirection = flags.contains(.maskShift) ? .backward : .forward
            DispatchQueue.main.async { [onSwitch] in
                onSwitch(direction)
            }
        }

        return nil
    }
}
