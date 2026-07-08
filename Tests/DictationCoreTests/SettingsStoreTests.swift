// SettingsStore (M5): typed config from a human-editable config.json. Corrupt or missing input
// must NEVER break the app: defaults + a status the UI can show.
import Foundation
import Testing
@testable import DictationCore

private func tempFile(_ name: String = "config.json") -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("dictation-tests-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent(name)
}

@Test func defaultsAreThePRDDefaults() {
    let s = Settings()
    #expect(s.trigger.mouseButton == 2)
    #expect(s.trigger.holdThresholdMs == 300)
    #expect(s.audio.maxDurationSec == 240)
    #expect(s.asr.timeoutSec == 15)
    #expect(s.asr.allowedLanguages == ["de", "en"])
    #expect(s.asr.fallbackLanguage == "de")
    #expect(s.cleanup.enabled == true)
    #expect(s.cleanup.fastModel == "qwen3:4b-instruct")
    #expect(s.cleanup.qualityModel == "qwen3:30b-a3b")
    #expect(s.cleanup.timeoutSec == 5)
    #expect(s.history.enabled == true)
    #expect(s.history.days == 30)
}

@Test func missingFileYieldsDefaults() {
    let (settings, status) = SettingsStore.load(from: tempFile())
    #expect(settings == Settings())
    #expect(status == .missingFile)
}

@Test func corruptJSONYieldsDefaultsAndStatus() throws {
    let url = tempFile()
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("{{{ kaputt".utf8).write(to: url)
    let (settings, status) = SettingsStore.load(from: url)
    #expect(settings == Settings())
    #expect(status == .corrupt)
}

@Test func partialJSONMergesOntoDefaults() throws {
    let url = tempFile()
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(#"{"cleanup": {"enabled": false}, "trigger": {"mouseButton": 3}}"#.utf8).write(to: url)
    let (settings, status) = SettingsStore.load(from: url)
    #expect(status == .loaded)
    #expect(settings.cleanup.enabled == false)          // from file
    #expect(settings.trigger.mouseButton == 3)          // from file
    #expect(settings.trigger.holdThresholdMs == 300)    // default kept
    #expect(settings.history.days == 30)                // default kept
}

@Test func saveThenLoadRoundTrips() throws {
    let url = tempFile()
    var s = Settings()
    s.cleanup.useQualityModel = true
    s.history.days = 7
    s.asr.allowedLanguages = ["de"]
    try SettingsStore.save(s, to: url)
    let (loaded, status) = SettingsStore.load(from: url)
    #expect(status == .loaded)
    #expect(loaded == s)
}

// MARK: v2 -- asr.engine

@Test func asrEngineDefaultsToWhisperkit() {
    #expect(Settings().asr.engine == "whisperkit")
}

@Test func asrEngineDecodesWhenPresent() throws {
    let json = Data(#"{"asr":{"engine":"parakeet"}}"#.utf8)
    let s = try JSONDecoder().decode(Settings.self, from: json)
    #expect(s.asr.engine == "parakeet")
}

@Test func asrEngineFallsBackWhenMissingOrWrongType() throws {
    let missing = try JSONDecoder().decode(Settings.self, from: Data(#"{"asr":{"timeoutSec":9}}"#.utf8))
    #expect(missing.asr.engine == "whisperkit")
    let wrong = try JSONDecoder().decode(Settings.self, from: Data(#"{"asr":{"engine":123}}"#.utf8))
    #expect(wrong.asr.engine == "whisperkit")
}
