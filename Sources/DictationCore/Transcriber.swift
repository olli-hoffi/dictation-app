import Foundation

/// The audio contract every engine consumes: 16 kHz, mono, Float32 PCM in [-1, 1].
public enum AudioContract {
    public static let sampleRate: Double = 16_000
    public static let channelCount: Int = 1
}

/// Result of transcribing one utterance.
public struct Transcript: Sendable, Equatable {
    /// The recognized text, trimmed.
    public let text: String
    /// BCP-47 language tag if the engine reports one (e.g. "de", "en"). Nil if unknown.
    public let language: String?

    public init(text: String, language: String? = nil) {
        self.text = text
        self.language = language
    }
}

/// A pluggable speech engine. Impls live in DictationApp (they pull in AppKit/CoreML deps);
/// the protocol lives here so DictationCore and the bake-off stay testable and light.
public protocol Transcriber: Sendable {
    /// Human-readable engine name for logs and the bake-off table.
    var name: String { get }

    /// Load models and warm caches so the first real transcription is not penalized.
    func warmUp() async throws

    /// Transcribe 16 kHz mono Float32 samples. Must be safe to call repeatedly after warmUp().
    /// `forcedLanguage` (BCP-47, e.g. "de") overrides an engine's own language detection; engines
    /// that cannot force a language ignore it.
    func transcribe(samples: [Float], forcedLanguage: String?) async throws -> Transcript
}

public extension Transcriber {
    /// Convenience for language-agnostic callers (the bake-off, tests): no forced language.
    func transcribe(samples: [Float]) async throws -> Transcript {
        try await transcribe(samples: samples, forcedLanguage: nil)
    }
}

public enum TranscriberError: Error, Sendable {
    case modelUnavailable(String)
    case engineFailed(String)
    case emptyTranscript
    case timedOut
}
