import Foundation
import DictationCore
import WhisperKit

/// The default ASR engine (M0 decision: only engine that gets Oliver's DE+EN terms right).
/// Promoted from the bake-off; identical behavior, plus a dummy inference in warmUp() so the
/// one-time CoreML specialization (~119 s on first inference per process) happens at app launch
/// instead of on the first real dictation.
actor WhisperKitEngine: Transcriber {
    nonisolated let name = "WhisperKit large-v3-turbo"
    private var kit: WhisperKit?

    /// The exact CoreML variant id; the friendly alias "large-v3-turbo" does NOT resolve.
    static let modelID = "openai_whisper-large-v3-v20240930_turbo"

    /// Where install-models.sh (and the M0 bake-off) stage the model. With download disabled,
    /// WhisperKit does not resolve its local hub cache on its own; the folder must be explicit.
    static var modelFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("huggingface/models/argmaxinc/whisperkit-coreml/\(modelID)")
    }

    func warmUp() async throws {
        // download: false -- the app runs strictly offline; models are staged by
        // scripts/install-models.sh (PRD constraint). Missing models must fail fast, not fetch.
        let folder = Self.modelFolder
        guard FileManager.default.fileExists(atPath: folder.path) else {
            throw TranscriberError.modelUnavailable("model folder missing: \(folder.path)")
        }
        let config = WhisperKitConfig(model: Self.modelID,
                                      modelFolder: folder.path,
                                      verbose: false, logLevel: .error,
                                      download: false)
        let kit = try await WhisperKit(config)
        self.kit = kit

        // One second of silence through the full pipeline forces model compilation now.
        var options = DecodingOptions()
        options.detectLanguage = true
        options.temperature = 0.0
        let silence = [Float](repeating: 0, count: Int(AudioContract.sampleRate))
        _ = try await kit.transcribe(audioArray: silence, decodeOptions: options)
    }

    func transcribe(samples: [Float]) async throws -> Transcript {
        try await transcribe(samples: samples, forcedLanguage: nil)
    }

    /// forcedLanguage overrides Whisper's per-utterance detection -- used for the one retry when
    /// detection lands outside the configured languages (e.g. a DE/EN dictation tagged "fr").
    func transcribe(samples: [Float], forcedLanguage: String?) async throws -> Transcript {
        guard let kit else { throw TranscriberError.modelUnavailable("WhisperKit not warmed up") }
        var options = DecodingOptions()
        if let forcedLanguage {
            options.language = forcedLanguage
            options.detectLanguage = false
        } else {
            options.detectLanguage = true
        }
        options.temperature = 0.0
        let results = try await kit.transcribe(audioArray: samples, decodeOptions: options)
        let text = results.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let lang = forcedLanguage ?? results.first?.language
        return Transcript(text: text, language: lang)
    }
}
