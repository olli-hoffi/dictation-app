import Foundation

/// Which speech engine the app runs. The choice lives here, as a pure value, so the app layer
/// stays thin and this mapping is unit-tested. Unknown or garbage config falls back to the
/// accuracy default (WhisperKit), never crashes.
public enum ASREngineKind: String, Sendable {
    case whisperKit
    case parakeet

    public init(configValue: String) {
        switch configValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "parakeet": self = .parakeet
        default:         self = .whisperKit
        }
    }
}
