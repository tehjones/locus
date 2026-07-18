import AppKit
import CoreGraphics
import Foundation
import LocusCore

private struct RunningAppInfo {
    let localizedName: String?
    let bundleID: String?
    let activationPolicy: NSApplication.ActivationPolicy?
}

final class WindowProvider {
    private static let windowListOptions: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    private static let prewarmQueue = DispatchQueue(label: "com.sergey.locus.window-prewarm", qos: .userInitiated)
    private var appInfoByPID: [pid_t: RunningAppInfo] = [:]

    func prewarm() {
        Self.prewarmQueue.async {
            autoreleasepool {
                _ = Self.rawWindows()
            }
        }
    }

    func snapshot() -> [WindowInfo] {
        guard let rawWindows = Self.rawWindows() else {
            return []
        }

        var livePIDs: Set<pid_t> = []
        let windows = rawWindows.compactMap { windowInfo(from: $0, livePIDs: &livePIDs) }
        appInfoByPID = appInfoByPID.filter { livePIDs.contains($0.key) }
        return windows
    }

    private static func rawWindows() -> [[String: Any]]? {
        CGWindowListCopyWindowInfo(windowListOptions, kCGNullWindowID) as? [[String: Any]]
    }

    func candidates(on display: DisplayInfo, windows: [WindowInfo]) -> [CandidateApp] {
        let displayWindows = windows.filter { window in
            window.isNormalAppWindow && display.frame.contains(window.center)
        }

        var result: [CandidateApp] = []
        var indexByID: [String: Int] = [:]

        for window in displayWindows {
            let appID = window.bundleID ?? "pid:\(window.pid)"
            if let index = indexByID[appID] {
                result[index].windows.append(window)
            } else {
                indexByID[appID] = result.count
                result.append(CandidateApp(
                    id: appID,
                    name: window.appName,
                    bundleID: window.bundleID,
                    pid: window.pid,
                    windows: [window]
                ))
            }
        }

        return result
    }

    private func windowInfo(from raw: [String: Any], livePIDs: inout Set<pid_t>) -> WindowInfo? {
        guard let rawID = raw[kCGWindowNumber as String],
              let rawPID = raw[kCGWindowOwnerPID as String],
              let ownerName = raw[kCGWindowOwnerName as String] as? String,
              let boundsDict = raw[kCGWindowBounds as String] as? [String: Any],
              let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
        else {
            return nil
        }

        let id = CGWindowID(Self.intValue(rawID))
        let pid = pid_t(Self.intValue(rawPID))
        let layer = Self.intValue(raw[kCGWindowLayer as String])
        let alpha = Self.doubleValue(raw[kCGWindowAlpha as String])
        guard layer == 0,
              alpha > 0,
              bounds.width >= 80,
              bounds.height >= 40,
              pid != getpid() else {
            return nil
        }

        livePIDs.insert(pid)
        let appInfo = appInfo(for: pid)
        guard appInfo.activationPolicy == .regular else {
            return nil
        }
        let title = raw[kCGWindowName as String] as? String

        return WindowInfo(
            id: id,
            pid: pid,
            ownerName: ownerName,
            appName: appInfo.localizedName ?? ownerName,
            bundleID: appInfo.bundleID,
            activationPolicy: appInfo.activationPolicy,
            title: title?.isEmpty == true ? nil : title,
            bounds: bounds,
            layer: layer,
            alpha: alpha
        )
    }

    private func appInfo(for pid: pid_t) -> RunningAppInfo {
        if let cached = appInfoByPID[pid] {
            return cached
        }

        let app = NSRunningApplication(processIdentifier: pid)
        let info = RunningAppInfo(
            localizedName: app?.localizedName,
            bundleID: app?.bundleIdentifier,
            activationPolicy: app?.activationPolicy
        )
        if info.activationPolicy == .regular {
            appInfoByPID[pid] = info
        }
        return info
    }

    private static func intValue(_ value: Any?) -> Int {
        if let value = value as? Int { return value }
        if let value = value as? UInt32 { return Int(value) }
        if let value = value as? NSNumber { return value.intValue }
        return 0
    }

    private static func doubleValue(_ value: Any?) -> Double {
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        if let value = value as? NSNumber { return value.doubleValue }
        return 0
    }
}
