import AppKit
import SwiftUI

final class OnboardingWindowController: NSWindowController {
    private let hostingController: NSHostingController<OnboardingView>

    init(view: OnboardingView) {
        let hostingController = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hostingController)
        window.title = "Set Up Locus"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 540, height: 350))
        window.center()

        self.hostingController = hostingController
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(view: OnboardingView) {
        hostingController.rootView = view
    }

    func present() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct OnboardingView: View {
    let isAccessibilityTrusted: Bool
    let onRequestAccessibility: () -> Void
    let onOpenSettings: () -> Void
    let onClose: () -> Void

    private var isReady: Bool {
        isAccessibilityTrusted
    }

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "rectangle.on.rectangle")
                .font(.system(size: 42, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            Text("Switch where you're working")
                .font(.title2.weight(.semibold))
                .padding(.top, 14)

            Text("Locus replaces ⌘Tab with an app switcher for the display you're using.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)
                .padding(.top, 6)

            PermissionCard(
                icon: "macwindow",
                title: "Accessibility",
                description: "Find app windows, handle ⌘Tab, and focus the app you choose.",
                isGranted: isAccessibilityTrusted,
                onRequest: onRequestAccessibility
            )
            .padding(.top, 26)

            Text(isReady
                 ? "You're ready. Locus is enabled from the menu bar."
                 : "Locus uses Accessibility only for switching between apps.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 18)

            Spacer(minLength: 22)

            Divider()

            HStack {
                if !isReady {
                    Button("Not Now", action: onClose)
                        .keyboardShortcut(.cancelAction)
                }

                Spacer()

                if !isReady {
                    Button("Open System Settings…", action: onOpenSettings)
                } else {
                    Button("Done", action: onClose)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.top, 16)
        }
        .padding(30)
        .frame(width: 540, height: 350)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct PermissionCard: View {
    let icon: String
    let title: String
    let description: String
    let isGranted: Bool
    let onRequest: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 16)

            if isGranted {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.green)
            } else {
                Button("Allow…", action: onRequest)
                    .accessibilityLabel("Allow \(title)")
            }
        }
        .padding(16)
        .background(Color.primary.opacity(0.045))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        }
    }
}
