import Foundation
import DictationCore
import FluidAudio
import WhisperKit

// Engine wrappers for the M0 bake-off. They conform to the DictationCore `Transcriber` contract so
// the winning one carries straight into M2. Actors so they satisfy the Sendable protocol and hold
// their loaded model safely.

// MARK: - Parakeet tdt-0.6b-v3 (FluidAudio), the speed favorite

actor ParakeetEngine: Transcriber {
    nonisolated let name = "Parakeet tdt-0.6b-v3 (FluidAudio)"
    private var manager: AsrManager?

    func warmUp() async throws {
        let models = try await AsrModels.downloadAndLoad(version: .v3)
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        self.manager = manager
    }

    func transcribe(samples: [Float], forcedLanguage: String?) async throws -> Transcript {
        guard let manager else { throw TranscriberError.modelUnavailable("Parakeet not warmed up") }
        var state = try TdtDecoderState()
        let result = try await manager.transcribe(samples, decoderState: &state)
        return Transcript(text: result.text.trimmingCharacters(in: .whitespacesAndNewlines), language: nil)
    }
}

// MARK: - WhisperKit large-v3-turbo (CoreML), the quality anchor for mixed DE/EN

actor WhisperKitEngine: Transcriber {
    nonisolated let name = "WhisperKit large-v3-turbo"
    private var kit: WhisperKit?

    func warmUp() async throws {
        // WhisperKit wants the exact CoreML variant id, not a friendly alias. This is the current
        // large-v3-turbo (the 632 MB v20240930 turbo in argmaxinc/whisperkit-coreml).
        let config = WhisperKitConfig(model: "openai_whisper-large-v3-v20240930_turbo",
                                      verbose: false, logLevel: .error)
        self.kit = try await WhisperKit(config)
    }

    func transcribe(samples: [Float], forcedLanguage: String?) async throws -> Transcript {
        guard let kit else { throw TranscriberError.modelUnavailable("WhisperKit not warmed up") }
        var options = DecodingOptions()
        options.detectLanguage = true
        options.temperature = 0.0
        let results = try await kit.transcribe(audioArray: samples, decodeOptions: options)
        let text = results.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let lang = results.first?.language
        return Transcript(text: text, language: lang)
    }
}
