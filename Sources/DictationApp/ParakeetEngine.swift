import Foundation
import DictationCore
import FluidAudio

/// Parakeet tdt-0.6b-v3 (FluidAudio) -- the optional v2 fast mode. Roughly 5x faster than
/// WhisperKit but mis-hears Oliver's DE+EN code-switching terms (the M0 finding), which the LLM
/// cleanup cannot repair; so it is off by default and the user opts in.
///
/// Offline like the rest of the app: models are staged by `scripts/install-models.sh`. `warmUp()`
/// checks the local cache and fails fast with a guided error if the models are missing -- it never
/// downloads at runtime (the PRD offline constraint). Ignores `forcedLanguage` (Parakeet has no
/// forced-language mode); reports its own detected language or nil.
actor ParakeetEngine: Transcriber {
    nonisolated let name = "Parakeet tdt-0.6b-v3 (FluidAudio)"
    private var manager: AsrManager?

    func warmUp() async throws {
        let dir = AsrModels.defaultCacheDirectory(for: .v3)
        guard AsrModels.modelsExist(at: dir) else {
            throw TranscriberError.modelUnavailable(
                "Parakeet models missing at \(dir.path) -- run scripts/install-models.sh")
        }
        // Models are on disk (checked above), so this loads from cache and does not fetch.
        let models = try await AsrModels.loadFromCache(version: .v3)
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
