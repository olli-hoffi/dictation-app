// ASREngineKind (v2): the pure "which speech engine" mapping. Unknown or garbage config must fall
// back to the accuracy default (WhisperKit), never crash.
import Testing
@testable import DictationCore

@Test func mapsKnownEngineValues() {
    #expect(ASREngineKind(configValue: "whisperkit") == .whisperKit)
    #expect(ASREngineKind(configValue: "parakeet") == .parakeet)
}

@Test func toleratesCaseAndWhitespace() {
    #expect(ASREngineKind(configValue: "  Parakeet ") == .parakeet)
    #expect(ASREngineKind(configValue: "WhisperKit") == .whisperKit)
}

@Test func defaultsUnknownToWhisperKit() {
    #expect(ASREngineKind(configValue: "") == .whisperKit)
    #expect(ASREngineKind(configValue: "garbage") == .whisperKit)
}
