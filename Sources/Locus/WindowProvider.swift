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
    func snapshot() -> [WindowInfo] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rawWindows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var appInfoByPID: [pid_t: RunningAppInfo] = [:]
        return rawWindows.compactMap { windowInfo(from: $0, appInfoByPID: &appInfoByPID) }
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

    private func windowInfo(from raw: [String: Any], appInfoByPID: inout [pid_t: RunningAppInfo]) -> WindowInfo? {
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
        let appInfo = appInfo(for: pid, cache: &appInfoByPID)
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
            layer: Self.intValue(raw[kCGWindowLayer as String]),
            alpha: Self.doubleValue(raw[kCGWindowAlpha as String])
        )
    }

    private func appInfo(for pid: pid_t, cache: inout [pid_t: RunningAppInfo]) -> RunningAppInfo {
        if let cached = cache[pid] {
            return cached
        }

        let app = NSRunningApplication(processIdentifier: pid)
        let info = RunningAppInfo(
            localizedName: app?.localizedName,
            bundleID: app?.bundleIdentifier,
            activationPolicy: app?.activationPolicy
        )
        cache[pid] = info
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
