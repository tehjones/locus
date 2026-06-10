import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import LocusCore

struct WindowActivationResult {
    let matchedAXWindow: Bool
    let focusedBeforeActivation: Bool
    let appUnhidden: Bool
    let appActivated: Bool
    let axFocusedApplication: Bool
    let axFrontmost: Bool
    let focusedAfterActivation: Bool

    var didTargetWindow: Bool {
        matchedAXWindow && (focusedBeforeActivation || focusedAfterActivation)
    }
}

private struct AXWindowSnapshot {
    let element: AXUIElement
    let number: CGWindowID?
    let frame: CGRect
    let title: String?
}

final class WindowActivator {
    private let axWindowNumberAttribute = "AXWindowNumber" as CFString

    @discardableResult
    func activate(_ candidate: CandidateApp, app: NSRunningApplication, activateAllWindows: Bool) -> WindowActivationResult {
        let appElement = AXUIElementCreateApplication(candidate.pid)
        let targetWindow = accessibilityWindow(for: candidate, appElement: appElement)

        let appUnhidden = app.unhide()
        let axFrontmost = setFrontmost(appElement)
        let axFocusedApplication = focusApplication(appElement)

        var focusedBeforeActivation = false
        if let targetWindow {
            focusedBeforeActivation = focus(targetWindow, appElement: appElement)
        }

        let appActivated = app.activate(options: activateAllWindows ? [.activateAllWindows] : [])

        var focusedAfterActivation = false
        if let targetWindow {
            focusedAfterActivation = focus(targetWindow, appElement: appElement)
        }

        return WindowActivationResult(
            matchedAXWindow: targetWindow != nil,
            focusedBeforeActivation: focusedBeforeActivation,
            appUnhidden: appUnhidden,
            appActivated: appActivated,
            axFocusedApplication: axFocusedApplication,
            axFrontmost: axFrontmost,
            focusedAfterActivation: focusedAfterActivation
        )
    }

    private func accessibilityWindow(for candidate: CandidateApp, appElement: AXUIElement) -> AXUIElement? {
        guard let windows = windowSnapshots(for: appElement), !windows.isEmpty else {
            return nil
        }

        let targetWindowIDs = Set(candidate.windows.map(\.id))
        if let exactMatch = windows.first(where: { snapshot in
            snapshot.number.map { targetWindowIDs.contains($0) } == true
        }) {
            return exactMatch.element
        }

        if windows.count == 1, candidate.windows.count == 1 {
            return windows[0].element
        }

        let scoredWindows = windows.compactMap { window -> (AXUIElement, CGFloat)? in
            let scores = candidate.windows.compactMap { score(window, against: $0) }
            guard let bestScore = scores.min() else {
                return nil
            }
            return (window.element, bestScore)
        }

        return scoredWindows.min { $0.1 < $1.1 }?.0
    }

    private func focus(_ window: AXUIElement, appElement: AXUIElement) -> Bool {
        var didFocus = false
        didFocus = AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success || didFocus
        didFocus = AXUIElementSetAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, window) == .success || didFocus
        didFocus = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue) == .success || didFocus
        didFocus = AXUIElementSetAttributeValue(window, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success || didFocus
        return didFocus
    }

    private func focusApplication(_ appElement: AXUIElement) -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        return AXUIElementSetAttributeValue(systemWide, kAXFocusedApplicationAttribute as CFString, appElement) == .success
    }

    private func setFrontmost(_ appElement: AXUIElement) -> Bool {
        AXUIElementSetAttributeValue(appElement, kAXFrontmostAttribute as CFString, kCFBooleanTrue) == .success
    }

    private func windowSnapshots(for appElement: AXUIElement) -> [AXWindowSnapshot]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success else {
            return nil
        }

        return (value as? [AXUIElement])?.compactMap(windowSnapshot)
    }

    private func windowSnapshot(for window: AXUIElement) -> AXWindowSnapshot? {
        guard stringAttribute(kAXRoleAttribute as CFString, from: window) == (kAXWindowRole as String),
              boolAttribute(kAXMinimizedAttribute as CFString, from: window) != true,
              let frame = frame(for: window) else {
            return nil
        }

        return AXWindowSnapshot(
            element: window,
            number: windowNumber(for: window),
            frame: frame,
            title: stringAttribute(kAXTitleAttribute as CFString, from: window)
        )
    }

    private func score(_ window: AXWindowSnapshot, against target: WindowInfo) -> CGFloat? {
        let frameDelta = delta(window.frame, target.bounds)
        if frameDelta < 24 {
            return frameDelta + (titleMatches(window, target: target) ? 0 : 12)
        }

        if hasMatchingTitle(window, target: target) {
            let sizeDelta = abs(window.frame.width - target.bounds.width) + abs(window.frame.height - target.bounds.height)
            if sizeDelta < 8 {
                return 100 + sizeDelta
            }
        }

        return nil
    }

    private func delta(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        abs(lhs.origin.x - rhs.origin.x)
            + abs(lhs.origin.y - rhs.origin.y)
            + abs(lhs.width - rhs.width)
            + abs(lhs.height - rhs.height)
    }

    private func titleMatches(_ window: AXWindowSnapshot, target: WindowInfo) -> Bool {
        guard target.title != nil else {
            return true
        }
        return hasMatchingTitle(window, target: target)
    }

    private func hasMatchingTitle(_ window: AXWindowSnapshot, target: WindowInfo) -> Bool {
        guard let targetTitle = target.title, !targetTitle.isEmpty else {
            return false
        }
        guard let title = window.title, !title.isEmpty else {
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

    private func boolAttribute(_ attribute: CFString, from element: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        return value as? Bool
    }

    private func windowNumber(for element: AXUIElement) -> CGWindowID? {
        let value = intAttribute(axWindowNumberAttribute, from: element)
        guard value > 0 else {
            return nil
        }
        return CGWindowID(value)
    }

    private func intAttribute(_ attribute: CFString, from element: AXUIElement) -> Int {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return 0
        }
        if let value = value as? Int { return value }
        if let value = value as? UInt32 { return Int(value) }
        if let value = value as? NSNumber { return value.intValue }
        return 0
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
