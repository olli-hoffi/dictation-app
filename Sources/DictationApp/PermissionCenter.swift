import Foundation
import AppKit
import ApplicationServices
import AVFAudio

/// Checks and requests the TCC permissions the app needs: Input Monitoring (the listen-only fn
/// tap), Accessibility (the active mouse tap + synthetic paste), and since M2 the Microphone.
struct PermissionStatus {
    var inputMonitoring: Bool
    var accessibility: Bool
    var postEvents: Bool
    var microphone: Bool

    var allReady: Bool { inputMonitoring && accessibility && microphone }
}

enum PermissionCenter {

    static func check() -> PermissionStatus {
        PermissionStatus(
            inputMonitoring: CGPreflightListenEventAccess(),
            accessibility: AXIsProcessTrusted(),
            postEvents: CGPreflightPostEventAccess(),
            microphone: AVAudioApplication.shared.recordPermission == .granted
        )
    }

    /// True only after an explicit denial (undetermined means the system prompt is still pending,
    /// which must not read as "blocked" on first launch).
    static var microphoneDenied: Bool {
        AVAudioApplication.shared.recordPermission == .denied
    }

    /// True when macOS would show the grant prompt on the next request (fresh install, or after
    /// a `tccutil reset`). Used to self-heal a blocked(microphone) state by re-asking.
    static var microphoneUndetermined: Bool {
        AVAudioApplication.shared.recordPermission == .undetermined
    }

    /// Ask for the microphone. macOS shows the system prompt on first ask; a denial afterwards is
    /// only fixable in System Settings (deep-link below).
    static func requestMicrophone(completion: @escaping (Bool) -> Void) {
        AVAudioApplication.requestRecordPermission { granted in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    /// Ask macOS for Input Monitoring. Shows the system prompt the first time; afterwards the user
    /// must toggle it in System Settings and (usually) relaunch the app.
    @discardableResult
    static func requestInputMonitoring() -> Bool {
        CGRequestListenEventAccess()
    }

    /// Ask for Accessibility. With prompt=true macOS shows the "open System Settings" dialog.
    @discardableResult
    static func requestAccessibility(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    @discardableResult
    static func requestPostEvents() -> Bool {
        CGRequestPostEventAccess()
    }

    /// Deep-link straight to the relevant System Settings pane.
    static func openSettings(_ pane: Pane) {
        if let url = URL(string: pane.urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    enum Pane {
        case inputMonitoring, accessibility, microphone
        var urlString: String {
            switch self {
            case .inputMonitoring:
                return "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
            case .accessibility:
                return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
            case .microphone:
                return "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
            }
        }
    }
}
