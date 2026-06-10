import AppKit
import SwiftUI

@main
struct LocusApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        MenuBarExtra("Locus", systemImage: "rectangle.on.rectangle") {
            MenuContent(appDelegate: appDelegate)
        }
    }
}
struct MenuContent: View {
    @ObservedObject var appDelegate: AppDelegate

    var body: some View {
        Button(appDelegate.arePermissionsGranted ? "Permissions: Granted" : "Request Permissions") {
            appDelegate.requestPermissions()
        }
        .disabled(appDelegate.arePermissionsGranted)

        Text(appDelegate.isAccessibilityTrusted ? "Accessibility: Granted" : "Accessibility: Not Granted")
            .font(.caption)
            .foregroundStyle(.secondary)

        Text(appDelegate.isEventListeningTrusted ? "Input Monitoring: Granted" : "Input Monitoring: Not Granted")
            .font(.caption)
            .foregroundStyle(.secondary)

        if !appDelegate.isAccessibilityTrusted {
            Button("Open Accessibility Settings") {
                appDelegate.openAccessibilitySettings()
            }
        }

        if !appDelegate.isEventListeningTrusted {
            Button("Open Input Monitoring Settings") {
                appDelegate.openInputMonitoringSettings()
            }
        }

        Divider()

        Text(appDelegate.shortcutStatus)
            .font(.caption)
            .foregroundStyle(.secondary)

        if appDelegate.canRetryShortcutActivation {
            Button("Retry Shortcut") {
                appDelegate.retryShortcutActivation()
            }
        }

        Button("Dump Active Display Windows") {
            appDelegate.dumpActiveDisplayWindows()
        }

        Text(appDelegate.lastDumpSummary)
            .font(.caption)
            .foregroundStyle(.secondary)

        Divider()

        Button("About Locus") {
            NSApplication.shared.orderFrontStandardAboutPanel(options: [
                .applicationName: "Locus",
                .applicationVersion: Self.applicationVersion,
                .credits: NSAttributedString(
                    string: "Experimental app switcher scoped to the active display.",
                    attributes: [.font: NSFont.systemFont(ofSize: 11)]
                ),
            ])
            if #available(macOS 14.0, *) {
                NSApplication.shared.activate()
            } else {
                NSRunningApplication.current.activate(options: [])
            }
        }

        Button("Quit") {
            NSApplication.shared.terminate(nil)
        }
    }

    private static var applicationVersion: String {
        let shortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "debug"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev"
        return "\(shortVersion) (\(build))"
    }
}
