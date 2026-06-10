import AppKit
import CoreGraphics
import Foundation

public enum SwitchDirection {
    case forward
    case backward
}

public struct WindowInfo: Identifiable {
    public let id: CGWindowID
    public let pid: pid_t
    public let ownerName: String
    public let appName: String
    public let bundleID: String?
    public let activationPolicy: NSApplication.ActivationPolicy?
    public let title: String?
    public let bounds: CGRect
    public let layer: Int
    public let alpha: Double

    public init(
        id: CGWindowID,
        pid: pid_t,
        ownerName: String,
        appName: String,
        bundleID: String?,
        activationPolicy: NSApplication.ActivationPolicy?,
        title: String?,
        bounds: CGRect,
        layer: Int,
        alpha: Double
    ) {
        self.id = id
        self.pid = pid
        self.ownerName = ownerName
        self.appName = appName
        self.bundleID = bundleID
        self.activationPolicy = activationPolicy
        self.title = title
        self.bounds = bounds
        self.layer = layer
        self.alpha = alpha
    }

    public var center: CGPoint {
        CGPoint(x: bounds.midX, y: bounds.midY)
    }

    public var isNormalAppWindow: Bool {
        layer == 0
            && alpha > 0
            && bounds.width >= 80
            && bounds.height >= 40
            && pid != getpid()
            && activationPolicy == .regular
    }
}

public struct CandidateApp: Identifiable {
    public let id: String
    public let name: String
    public let bundleID: String?
    public let pid: pid_t
    public var windows: [WindowInfo]

    public init(
        id: String,
        name: String,
        bundleID: String?,
        pid: pid_t,
        windows: [WindowInfo]
    ) {
        self.id = id
        self.name = name
        self.bundleID = bundleID
        self.pid = pid
        self.windows = windows
    }
}
