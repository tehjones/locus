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
        if appDelegate.arePermissionsGranted {
            Toggle("Enable Locus", isOn: Binding(
                get: { appDelegate.isLocusEnabled },
                set: { appDelegate.setLocusEnabled($0) }
            ))

            if appDelegate.canRetryShortcutActivation {
                Text("⌘Tab isn't active.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Try Again") {
                    appDelegate.retryShortcutActivation()
                }
            }
        } else {
            Button("Set Up Locus…") {
                appDelegate.showOnboarding()
            }
        }

        Divider()

        if Self.showsDiagnostics {
            Menu("Diagnostics") {
                Button("Dump Active Display Windows") {
                    appDelegate.dumpActiveDisplayWindows()
                }

                Text(appDelegate.lastDumpSummary)
            }
        }

        Button("About Locus") {
            NSApplication.shared.orderFrontStandardAboutPanel(options: [
                .applicationName: "Locus",
                .applicationIcon: NSApplication.shared.applicationIconImage ?? NSImage(),
                .applicationVersion: Self.applicationVersion,
                .credits: NSAttributedString(
                    string: "The familiar macOS app switcher, scoped to the active display.",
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

    private static var showsDiagnostics: Bool {
        ProcessInfo.processInfo.environment["LOCUS_DEBUG"] == "1"
    }
}
