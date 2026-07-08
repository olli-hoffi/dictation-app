// SnippetEngine (M5): deterministic fuzzy matching of voice snippets on the raw transcript.
// The ASR-variant fixtures below are REAL WhisperKit outputs from the M0 corpus (snip_01..03)
// plus the variants the PRD names ("Slashgold", "Slash Golt") -- the matcher must catch all.
import Foundation
import Testing
@testable import DictationCore

private let gold = Snippet(id: "gold", trigger: "slash gold",
                           aliases: ["schrägstrich gold"],
                           expansion: "Viele Grüße\nOliver")
private let addr = Snippet(id: "addr", trigger: "slash adresse",
                           expansion: "Musterstraße 1, 60313 Frankfurt")

private func engine(_ snippets: [Snippet] = [gold, addr], threshold: Double = 0.82) -> SnippetEngine {
    SnippetEngine(config: SnippetConfig(snippets: snippets, matchThreshold: threshold))
}

// MARK: config parsing

@Test func snippetConfigParsesFromJSON() throws {
    let json = """
    {"matchThreshold": 0.9,
     "snippets": [{"id": "gold", "trigger": "slash gold", "aliases": ["schrägstrich gold"],
                   "expansion": "Viele Grüße", "threshold": 0.85}]}
    """
    let config = try JSONDecoder().decode(SnippetConfig.self, from: Data(json.utf8))
    #expect(config.matchThreshold == 0.9)
    #expect(config.snippets.first?.id == "gold")
    #expect(config.snippets.first?.threshold == 0.85)
    #expect(config.snippets.first?.aliases == ["schrägstrich gold"])
}

// MARK: whole-utterance matches (LLM is skipped for these)

@Test func wholeUtteranceExactMatches() {
    // real WhisperKit output for snip_01_whole.wav
    let outcome = engine().match("slash gold")
    #expect(outcome == .whole(id: "gold", expansion: gold.expansion))
}

@Test func wholeUtteranceWithPunctuationAndCaseMatches() {
    let outcome = engine().match("Slash Gold.")
    #expect(outcome == .whole(id: "gold", expansion: gold.expansion))
}

@Test func wholeUtteranceJoinedTokenMatches() {
    let outcome = engine().match("Slashgold")
    #expect(outcome == .whole(id: "gold", expansion: gold.expansion))
}

@Test func wholeUtteranceNearMissTypoMatches() {
    let outcome = engine().match("Slash Golt.")
    #expect(outcome == .whole(id: "gold", expansion: gold.expansion))
}

@Test func aliasMatchesWhole() {
    let outcome = engine().match("Schrägstrich Gold")
    #expect(outcome == .whole(id: "gold", expansion: gold.expansion))
}

@Test func unrelatedUtteranceDoesNotMatch() {
    #expect(engine().match("hallo welt wie geht es dir heute") == .none)
}

@Test func badMisHearingStaysBelowThreshold() {
    // Parakeet's mis-hearing from the M0 corpus; must NOT match (this is why WhisperKit won M0)
    #expect(engine([gold]).match("slash go it bitte einfügen und noch mehr text dahinter damit es kein whole match ist") == .none)
}

@Test func perSnippetThresholdOverrideWins() {
    var strict = gold
    strict.threshold = 0.95
    #expect(engine([strict]).match("Slash Golt.") == .none)   // 0.9 similarity < 0.95
}

// MARK: inline matches (sentinel composition with the cleanup)

@Test func inlineMatchInRealTranscriptSplitsParts() {
    // real WhisperKit output for snip_02_inline.wav
    let raw = "Bitte füge hier slash gold ein und schreibe danach noch einen kurzen Abschlusssatz dazu."
    guard case .inline(let parts) = engine().match(raw) else {
        Issue.record("expected inline match")
        return
    }
    #expect(parts == [
        .text("Bitte füge hier"),
        .expansion(id: "gold", expansion: gold.expansion),
        .text("ein und schreibe danach noch einen kurzen Abschlusssatz dazu."),
    ])
}

@Test func inlineSloppyRealTranscriptMatches() {
    // real WhisperKit output for snip_03_sloppy.wav ("Slash gold," mid-sentence)
    let raw = "Say it fast and a bit slurred, as it naturally would. Slash gold, bitte einfügen."
    guard case .inline(let parts) = engine().match(raw) else {
        Issue.record("expected inline match")
        return
    }
    #expect(parts.contains(.expansion(id: "gold", expansion: gold.expansion)))
    #expect(parts.first == .text("Say it fast and a bit slurred, as it naturally would."))
}

@Test func twoDifferentSnippetsInlineInOneUtterance() {
    let raw = "am ende bitte slash gold einfügen und oben slash adresse verwenden bitte"
    guard case .inline(let parts) = engine().match(raw) else {
        Issue.record("expected inline match")
        return
    }
    let ids = parts.compactMap { if case .expansion(let id, _) = $0 { return id } else { return nil } }
    #expect(ids == ["gold", "addr"])
}

// MARK: sentinel plumbing + composition

@Test func sentinelTextReplacesSpansAndMapsExpansions() {
    let raw = "Bitte füge hier slash gold ein und schreibe danach noch einen kurzen Abschlusssatz dazu."
    guard case .inline(let parts) = engine().match(raw) else {
        Issue.record("expected inline match")
        return
    }
    let sentinelText = SnippetEngine.sentinelText(for: parts)
    #expect(sentinelText == "Bitte füge hier ⟦S:gold⟧ ein und schreibe danach noch einen kurzen Abschlusssatz dazu.")
    #expect(SnippetEngine.sentinels(for: parts) == ["⟦S:gold⟧": gold.expansion])
}

@Test func composeReplacesSentinelsInCleanedText() {
    let cleaned = "Bitte füge hier ⟦S:gold⟧ ein und schreibe danach noch einen kurzen Abschlusssatz dazu."
    let result = SnippetEngine.compose(cleaned, sentinels: ["⟦S:gold⟧": "Viele Grüße\nOliver"])
    #expect(result == "Bitte füge hier Viele Grüße\nOliver ein und schreibe danach noch einen kurzen Abschlusssatz dazu.")
}

@Test func composeRawJoinsPartsWithoutCleanup() {
    // the cleanup-off / cleanup-failed path: expansion still inserted, surrounding text raw
    let parts: [InlinePart] = [
        .text("Bitte füge hier"),
        .expansion(id: "gold", expansion: "Viele Grüße\nOliver"),
        .text("ein danke."),
    ]
    #expect(SnippetEngine.composeRaw(parts) == "Bitte füge hier Viele Grüße\nOliver ein danke.")
}
