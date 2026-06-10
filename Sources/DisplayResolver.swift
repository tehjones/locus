import AppKit
import CoreGraphics

struct DisplayInfo: Identifiable {
    let id: CGDirectDisplayID
    let frame: CGRect
    let appKitFrame: CGRect
    let name: String
}

final class DisplayResolver {
    func activeDisplay(from windows: [WindowInfo]) -> DisplayInfo? {
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           let frontWindow = windows.first(where: { $0.pid == pid && $0.isNormalAppWindow }),
           let display = display(containing: frontWindow.center) {
            return display
        }

        if let mouseLocation = CGEvent(source: nil)?.location,
           let display = display(containing: mouseLocation) {
            return display
        }

        return displays().first
    }

    private func display(containing point: CGPoint) -> DisplayInfo? {
        displays().first { $0.frame.contains(point) }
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
}
