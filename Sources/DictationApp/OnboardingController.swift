import AppKit
import SwiftUI

/// The M6 onboarding window (PRD §Berechtigungen): three permission rows with live status
/// (1 Hz poll while open -- TCC has no change notification), a grant button and deep link per
/// row, the Globe-key recommendation, and a restart offer when a fresh Input Monitoring or
/// Accessibility grant is detected (those often only apply after relaunch).
final class OnboardingController {
    private var window: NSWindow?
    private var model: OnboardingModel?

    var isOpen: Bool { window?.isVisible ?? false }

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let model = OnboardingModel()
        self.model = model
        let hosting = NSHostingController(rootView: OnboardingView(model: model))
        let window = NSWindow(contentViewController: hosting)
        window.title = "Dictation OS Setup"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
        model.onClose = { [weak self] in self?.close() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        model?.stop()
        window?.orderOut(nil)
        window = nil
        model = nil
    }
}

final class OnboardingModel: ObservableObject {
    @Published var status = PermissionCenter.check()
    /// True when Input Monitoring or Accessibility flipped to granted while this window was
    /// open -- those grants usually need an app relaunch to take effect on the event taps.
    @Published var freshTapGrant = false

    private let initialStatus = PermissionCenter.check()
    private var timer: Timer?
    var onClose: (() -> Void)?

    init() {
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = PermissionCenter.check()
            self.status = now
            if (!self.initialStatus.inputMonitoring && now.inputMonitoring)
                || (!self.initialStatus.accessibility && now.accessibility) {
                self.freshTapGrant = true
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-n", path]
        try? task.run()
        NSApp.terminate(nil)
    }
}

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Dictation OS needs three permissions")
                .font(.headline)

            row(granted: model.status.microphone,
                title: "Microphone",
                detail: "Records your dictation. Without it, nothing can be transcribed.",
                grant: { PermissionCenter.requestMicrophone { _ in } },
                settings: { PermissionCenter.openSettings(.microphone) })

            row(granted: model.status.inputMonitoring,
                title: "Input Monitoring",
                detail: "Detects the fn key (hold to dictate). Without it, the fn trigger is dead.",
                grant: { PermissionCenter.requestInputMonitoring() },
                settings: { PermissionCenter.openSettings(.inputMonitoring) })

            row(granted: model.status.accessibility,
                title: "Accessibility",
                detail: "Middle-click trigger and automatic pasting. Without it, text only lands on the clipboard.",
                grant: { PermissionCenter.requestAccessibility(prompt: true) },
                settings: { PermissionCenter.openSettings(.accessibility) })

            Divider()

            Text("Tip: set the Globe key to \"No Action\" in System Settings → Keyboard, so holding fn does not open the emoji picker while you dictate.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if model.freshTapGrant {
                HStack {
                    Text("A trigger permission was just granted — it takes effect after a restart.")
                        .font(.callout)
                    Spacer()
                    Button("Restart now") { model.relaunch() }
                }
                .padding(8)
                .background(Color.yellow.opacity(0.15))
                .cornerRadius(6)
            }

            HStack {
                Spacer()
                Button("Done") { model.onClose?() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func row(granted: Bool, title: String, detail: String,
                     grant: @escaping () -> Void, settings: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundColor(granted ? .green : .red)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).bold()
                Text(detail).font(.callout).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if !granted {
                VStack(spacing: 4) {
                    Button("Grant") { grant() }
                    Button("Settings…") { settings() }
                        .font(.callout)
                }
            }
        }
    }
}
