import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

final class WindowActivator {
    private let windowNumberAttribute = "AXWindowNumber" as CFString

    func activate(_ candidate: CandidateApp, app: NSRunningApplication) {
        let appElement = AXUIElementCreateApplication(candidate.pid)
        let targetWindow = accessibilityWindow(for: candidate, appElement: appElement)

        if let targetWindow {
            focus(targetWindow, appElement: appElement)
        }

        app.activate(options: [.activateIgnoringOtherApps])

        if let targetWindow {
            focus(targetWindow, appElement: appElement)
        }
    }

    private func accessibilityWindow(for candidate: CandidateApp, appElement: AXUIElement) -> AXUIElement? {
        guard let windows = windows(for: appElement), !windows.isEmpty else {
            return nil
        }

        for target in candidate.windows {
            if let exactMatch = windows.first(where: { windowNumber(for: $0) == target.id }) {
                return exactMatch
            }
        }

        if windows.count == 1 {
            return windows[0]
        }

        let scoredWindows = windows.compactMap { window -> (AXUIElement, CGFloat)? in
            let scores = candidate.windows.compactMap { score(window, against: $0) }
            guard let bestScore = scores.min(), bestScore < 24 else {
                return nil
            }
            return (window, bestScore)
        }

        return scoredWindows.min { $0.1 < $1.1 }?.0
    }

    private func focus(_ window: AXUIElement, appElement: AXUIElement) {
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, window)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(window, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }

    private func windows(for appElement: AXUIElement) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success else {
            return nil
        }
        return value as? [AXUIElement]
    }

    private func windowNumber(for window: AXUIElement) -> CGWindowID? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, windowNumberAttribute, &value) == .success else {
            return nil
        }

        if let value = value as? NSNumber {
            return CGWindowID(value.uint32Value)
        }
        return nil
    }

    private func score(_ window: AXUIElement, against target: WindowInfo) -> CGFloat? {
        guard let frame = frame(for: window) else {
            return nil
        }

        let frameDelta =
            abs(frame.origin.x - target.bounds.origin.x)
            + abs(frame.origin.y - target.bounds.origin.y)
            + abs(frame.width - target.bounds.width)
            + abs(frame.height - target.bounds.height)

        guard titleMatches(window, target: target) else {
            return frameDelta + 500
        }

        return frameDelta
    }

    private func titleMatches(_ window: AXUIElement, target: WindowInfo) -> Bool {
        guard let targetTitle = target.title, !targetTitle.isEmpty else {
            return true
        }
        guard let title = stringAttribute(kAXTitleAttribute as CFString, from: window), !title.isEmpty else {
            return false
        }
        return title == targetTitle
    }

    private func frame(for window: AXUIElement) -> CGRect? {
        guard let position = pointAttribute(kAXPositionAttribute as CFString, from: window),
              let size = sizeAttribute(kAXSizeAttribute as CFString, from: window) else {
            return nil
        }
        return CGRect(origin: position, size: size)
    }

    private func stringAttribute(_ attribute: CFString, from element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private func pointAttribute(_ attribute: CFString, from element: AXUIElement) -> CGPoint? {
        guard let value = axValue(attribute, from: element, expectedType: .cgPoint) else {
            return nil
        }

        var point = CGPoint.zero
        guard AXValueGetValue(value, .cgPoint, &point) else {
            return nil
        }
        return point
    }

    private func sizeAttribute(_ attribute: CFString, from element: AXUIElement) -> CGSize? {
        guard let value = axValue(attribute, from: element, expectedType: .cgSize) else {
            return nil
        }

        var size = CGSize.zero
        guard AXValueGetValue(value, .cgSize, &size) else {
            return nil
        }
        return size
    }

    private func axValue(_ attribute: CFString, from element: AXUIElement, expectedType: AXValueType) -> AXValue? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let rawValue = value,
              CFGetTypeID(rawValue) == AXValueGetTypeID() else {
            return nil
        }

        let axValue = rawValue as! AXValue
        guard AXValueGetType(axValue) == expectedType else {
            return nil
        }
        return axValue
    }
}
