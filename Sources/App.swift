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
        Button(appDelegate.isAccessibilityTrusted ? "Accessibility: Granted" : "Accessibility: Not Granted") {
            appDelegate.requestAccessibilityPermission()
        }
        .disabled(appDelegate.isAccessibilityTrusted)

        Divider()

        Text(appDelegate.isKeyboardInterceptorRunning ? "Test shortcut: Cmd+Option+Tab" : "Test shortcut inactive")
            .font(.caption)
            .foregroundStyle(.secondary)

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
                .applicationVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "debug",
                .credits: NSAttributedString(
                    string: "Experimental app switcher scoped to the active display.",
                    attributes: [.font: NSFont.systemFont(ofSize: 11)]
                ),
            ])
            NSApplication.shared.activate(ignoringOtherApps: true)
        }

        Button("Quit") {
            NSApplication.shared.terminate(nil)
        }
    }
}
