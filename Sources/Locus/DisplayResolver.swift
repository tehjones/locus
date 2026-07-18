import AppKit
import ApplicationServices
import CoreGraphics
import LocusCore

struct DisplayInfo: Identifiable {
    let id: CGDirectDisplayID
    let frame: CGRect
    let appKitFrame: CGRect
    let name: String
}

final class DisplayResolver {
    func activeDisplay(from windows: [WindowInfo]) -> DisplayInfo? {
        let availableDisplays = displays()
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

        if let frontmostPID,
           let frontWindow = windows.first(where: { $0.pid == frontmostPID && $0.isNormalAppWindow }),
           let display = display(containing: frontWindow.center, in: availableDisplays) {
            return display
        }

        if let frontmostPID,
           let focusedWindowCenter = focusedWindowCenter(for: frontmostPID),
           let display = display(containing: focusedWindowCenter, in: availableDisplays) {
            return display
        }

        if let mouseLocation = CGEvent(source: nil)?.location,
           let display = display(containing: mouseLocation, in: availableDisplays) {
            return display
        }

        return availableDisplays.first
    }

    private func display(containing point: CGPoint, in displays: [DisplayInfo]) -> DisplayInfo? {
        displays.first { $0.frame.contains(point) }
    }

    private func displays() -> [DisplayInfo] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)

        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        let error = ids.withUnsafeMutableBufferPointer { buffer in
            CGGetActiveDisplayList(count, buffer.baseAddress, &count)
        }
        guard error == .success else { return [] }

        return ids.prefix(Int(count)).map { id in
            let screen = screen(for: id)
            return DisplayInfo(
                id: id,
                frame: CGDisplayBounds(id),
                appKitFrame: screen?.frame ?? CGDisplayBounds(id),
                name: screen?.localizedName ?? "Display \(id)"
            )
        }
    }

    private func screen(for id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return false
            }
            return number.uint32Value == id
        }
    }

    private func focusedWindowCenter(for pid: pid_t) -> CGPoint? {
        let appElement = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let rawValue = value,
              CFGetTypeID(rawValue) == AXUIElementGetTypeID() else {
            return nil
        }

        let window = rawValue as! AXUIElement
        guard let position = pointAttribute(kAXPositionAttribute as CFString, from: window),
              let size = sizeAttribute(kAXSizeAttribute as CFString, from: window) else {
            return nil
        }

        return CGPoint(x: position.x + size.width / 2, y: position.y + size.height / 2)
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
