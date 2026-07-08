import Foundation
import AVFoundation
import Speech
import DictationCore

// Apple SpeechAnalyzer (macOS 26) reference engine. The PRD keeps it as a baseline only: it
// transcribes per-language, so it is structurally weak for the DE/EN code-switching Oliver does.
// We pin it to German (his primary) and let it stand as the on-device Apple reference.
//
// If the German model asset is not installed and cannot be downloaded, warmUp throws and the
// bake-off simply excludes this engine. The real decision is Parakeet vs WhisperKit.

actor AppleSpeechEngine: Transcriber {
    nonisolated let name = "Apple SpeechAnalyzer (de-DE)"
    private let localeID = "de-DE"

    private func makeTranscriber() async -> SpeechTranscriber {
        let locale = Locale(identifier: localeID)
        let resolved = await SpeechTranscriber.supportedLocale(equivalentTo: locale) ?? locale
        return SpeechTranscriber(locale: resolved, preset: .transcription)
    }

    func warmUp() async throws {
        let transcriber = await makeTranscriber()
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
    }

    func transcribe(samples: [Float], forcedLanguage: String?) async throws -> Transcript {
        guard !samples.isEmpty else { throw TranscriberError.emptyTranscript }
        let transcriber = await makeTranscriber()
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        // Analyze from a file: write the 16 kHz samples to a temp WAV and read it back.
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("asr-apple-\(UUID().uuidString).wav")
        try writeWav16kMono(samples: samples, to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let audioFile = try AVAudioFile(forReading: tmp)

        // Consume the results stream concurrently with the analysis.
        async let collected: String = {
            var acc = AttributedString()
            for try await result in transcriber.results {
                acc.append(result.text)
            }
            return String(acc.characters)
        }()

        if let last = try await analyzer.analyzeSequence(from: audioFile) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        }

        let text = try await collected
        return Transcript(text: text.trimmingCharacters(in: .whitespacesAndNewlines), language: localeID)
    }
}
