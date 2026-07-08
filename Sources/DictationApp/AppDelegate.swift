import AppKit
import DictationCore
import ServiceManagement

/// App wiring: menu bar + permissions + the two event taps, handing semantic trigger events to
/// the AppCoordinator, which drives the unit-tested DictationCore state machine (M3).
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let menu = MenuBarController()
    private let triggers = TriggerManager()
    private let onboarding = OnboardingController()
    private var coordinator: AppCoordinator!

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSLog("Dictation OS \(DictationCore.version) — starting")
        coordinator = AppCoordinator(menu: menu)

        menu.onQuit = { NSApp.terminate(nil) }
        menu.onRecheckPermissions = { [weak self] in self?.refreshPermissions(requesting: true) }
        menu.onOpenInputMonitoring = { PermissionCenter.openSettings(.inputMonitoring) }
        menu.onOpenAccessibility = { PermissionCenter.openSettings(.accessibility) }
        menu.onOpenMicrophone = { PermissionCenter.openSettings(.microphone) }
        menu.onCopyLastTranscript = { [weak self] in self?.coordinator.copyLastTranscript() }
        menu.onRetryLast = { [weak self] in self?.coordinator.retryLastRecording() }
        menu.onToggleCleanup = { [weak self] in self?.coordinator.toggleCleanup() }
        menu.onToggleQuality = { [weak self] in self?.coordinator.toggleQualityModel() }
        menu.onToggleFastMode = { [weak self] in self?.coordinator.toggleFastMode() }
        menu.onCopyHistoryText = { [weak self] text in self?.coordinator.copyHistoryText(text) }
        menu.onDeleteHistory = { [weak self] in self?.coordinator.deleteHistory() }
        menu.onOpenConfigFile = { NSWorkspace.shared.open(AppCoordinator.configURL) }
        menu.onOpenSnippetsFile = { NSWorkspace.shared.open(AppCoordinator.snippetsURL) }
        // Opening the menu re-checks permissions (PRD re-check point) + refreshes the history.
        menu.onMenuOpened = { [weak self] in
            guard let self else { return }
            self.coordinator.reviewPermissions()
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm"
            self.menu.setHistory(self.coordinator.recentHistory(10).map { entry in
                let text = entry.cleaned ?? entry.raw
                let preview = text.count > 60 ? String(text.prefix(57)) + "…" : text
                return ("\(formatter.string(from: entry.timestamp))  \(preview)", text)
            })
        }
        // Trigger settings come from config.json (live-reloaded); the taps live here.
        coordinator.onTriggerSettings = { [weak self] trigger in
            guard let self else { return }
            self.triggers.config.mouseButtonNumber = Int64(trigger.mouseButton)
            self.triggers.config.holdThreshold = Double(trigger.holdThresholdMs) / 1000.0
            self.triggers.config.consumeModifiedMouse = trigger.consumeModifiedClicks
        }

        // Fail-open: in blocked/error states the taps pass every event through untouched (PRD).
        coordinator.onFailOpenChange = { [weak self] failOpen in
            self?.triggers.config.enabled = !failOpen
        }
        // While blocked on Input Monitoring, the 1 Hz poll retries tap creation until it works.
        coordinator.onRetryTaps = { [weak self] in
            guard let self else { return false }
            self.triggers.stop()
            let (mouseOK, fnOK) = self.triggers.start()
            return mouseOK && fnOK
        }

        // Waking from sleep is another re-check point (permissions may have changed meanwhile).
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            NSLog("[perms] re-check after wake")
            self?.coordinator.reviewPermissions()
        }

        menu.onShowOnboarding = { [weak self] in self?.onboarding.show() }
        menu.onToggleLoginItem = { [weak self] in self?.toggleLoginItem() }

        coordinator.bootstrapConfiguration() // config.json + snippets.json, live-reloaded
        refreshPermissions(requesting: true)
        startTaps()
        coordinator.start()             // WhisperKit warm-up; masks the CoreML cold start
        coordinator.reviewPermissions() // enters blocked now if something is already denied
        menu.setLoginItem(enabled: SMAppService.mainApp.status == .enabled)

        // First-run guidance: if anything is missing, open the setup window (M6 onboarding).
        // DICTATION_ONBOARDING=1 forces it, so the window is launch-testable headless.
        if !PermissionCenter.check().allReady
            || ProcessInfo.processInfo.environment["DICTATION_ONBOARDING"] == "1" {
            onboarding.show()
            NSLog("[onboarding] setup window shown")
        }
    }

    private func toggleLoginItem() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            NSLog("[login-item] toggle failed: \(error)")
        }
        menu.setLoginItem(enabled: service.status == .enabled)
        NSLog("[login-item] now \(service.status == .enabled ? "enabled" : "disabled")")
    }

    private func refreshPermissions(requesting: Bool) {
        var status = PermissionCenter.check()
        if requesting {
            if !status.inputMonitoring { PermissionCenter.requestInputMonitoring() }
            if !status.accessibility { PermissionCenter.requestAccessibility(prompt: true) }
            if !status.microphone {
                PermissionCenter.requestMicrophone { [weak self] granted in
                    NSLog("[perms] microphone \(granted ? "granted" : "denied")")
                    self?.coordinator.reviewPermissions()
                }
            }
            status = PermissionCenter.check()
        }
        menu.setPermissions(status)
        NSLog("[perms] mic=\(status.microphone) inputMonitoring=\(status.inputMonitoring) accessibility=\(status.accessibility) postEvents=\(status.postEvents)")
    }

    private func startTaps() {
        triggers.onEvent = { [weak self] event in self?.handle(event) }
        let (mouseOK, fnOK) = triggers.start()
        NSLog("[taps] mouse=\(mouseOK ? "OK" : "FAILED") fn=\(fnOK ? "OK" : "FAILED")")
        if !(mouseOK && fnOK) {
            coordinator.reportTapsFailed()
        }
    }

    private func handle(_ event: TriggerEvent) {
        NSLog("[trigger] \(event)")
        menu.setLastEvent("\(event)")
        coordinator.handle(event)
    }
}
