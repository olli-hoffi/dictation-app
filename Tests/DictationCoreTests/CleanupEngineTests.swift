// CleanupEngine (M4): Ollama client with the PRD's guards. Tested against a mock transport --
// the engine must NEVER throw outward and NEVER block a dictation: every failure returns the raw
// text with a fallback reason.
import Foundation
import Testing
@testable import DictationCore

// MARK: mock transport

final class MockTransport: CleanupTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    var requests: [URLRequest] { lock.withLock { _requests } }

    /// Handler decides the reply per request; set before use.
    var handler: @Sendable (URLRequest) async throws -> (data: Data, statusCode: Int)

    init(handler: @escaping @Sendable (URLRequest) async throws -> (data: Data, statusCode: Int)) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> (data: Data, statusCode: Int) {
        lock.withLock { _requests.append(request) }
        return try await handler(request)
    }
}

private func chatReply(_ content: String) -> Data {
    try! JSONSerialization.data(withJSONObject: ["message": ["role": "assistant", "content": content]])
}

/// A well-formed engine reply: the assistant content is the JSON envelope {"cleaned": ...}.
private func cleanedReply(_ text: String) -> Data {
    let payload = String(data: try! JSONSerialization.data(withJSONObject: ["cleaned": text]), encoding: .utf8)!
    return chatReply(payload)
}

private func tagsReply(_ names: [String]) -> Data {
    try! JSONSerialization.data(withJSONObject: ["models": names.map { ["name": $0] }])
}

private let rawSentence = "ähm also ich wollte halt nur sagen dass das neue Feature jetzt endlich fertig ist"

// MARK: skip + happy path

@Test func shortDictationsSkipCleanup() async {
    let transport = MockTransport { _ in (cleanedReply("nie gefragt"), 200) }
    let engine = CleanupEngine(config: CleanupConfig(), transport: transport)
    let result = await engine.cleanup("zu kurz halt")
    #expect(result.text == "zu kurz halt")
    #expect(result.outcome == .skippedShort)
    #expect(transport.requests.isEmpty)
}

@Test func validReplyIsReturnedCleaned() async {
    let cleaned = "Also ich wollte nur sagen, dass das neue Feature jetzt endlich fertig ist."
    let transport = MockTransport { _ in (cleanedReply(cleaned), 200) }
    let engine = CleanupEngine(config: CleanupConfig(), transport: transport)
    let result = await engine.cleanup(rawSentence)
    #expect(result.text == cleaned)
    #expect(result.outcome == .cleaned)
}

@Test func requestCarriesThePRDParameters() async throws {
    let transport = MockTransport { _ in (cleanedReply("Also ich wollte nur sagen, dass das neue Feature jetzt endlich fertig ist."), 200) }
    var config = CleanupConfig()
    config.fastModel = "qwen3:4b-instruct"
    let engine = CleanupEngine(config: config, transport: transport)
    _ = await engine.cleanup(rawSentence)

    let request = try #require(transport.requests.first)
    #expect(request.url?.path == "/api/chat")
    let body = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as! [String: Any]
    #expect(body["model"] as? String == "qwen3:4b-instruct")
    #expect(body["stream"] as? Bool == false)
    #expect(body["keep_alive"] as? String == "60m")
    let options = body["options"] as! [String: Any]
    #expect(options["temperature"] as? Double == 0.1)
    #expect((options["num_predict"] as? Int ?? 0) >= 64)
    // fast model is a non-thinking build: no think flag
    #expect(body["think"] == nil)
    // JSON framing: forced json output, transcript as a data field in the last user message
    // (data framing is what stops the model from executing instruction-shaped dictations)
    #expect(body["format"] as? String == "json")
    let messages = body["messages"] as! [[String: String]]
    #expect(messages.first?["role"] == "system")
    let lastContent = try #require(messages.last?["content"]).data(using: .utf8)!
    let payload = try JSONSerialization.jsonObject(with: lastContent) as! [String: String]
    #expect(payload["transcript"] == rawSentence)
    // few-shots present (at least 2 user/assistant pairs between system and final user)
    #expect(messages.count >= 6)
}

@Test func unparseableReplyFallsBackToRaw() async {
    // Long enough to pass the length gate; not the JSON envelope the contract demands.
    let transport = MockTransport { _ in
        (chatReply("Also ich wollte nur sagen, dass das neue Feature jetzt endlich fertig ist."), 200)
    }
    let engine = CleanupEngine(config: CleanupConfig(), transport: transport)
    let result = await engine.cleanup(rawSentence)
    #expect(result.text == rawSentence)
    #expect(result.outcome == .fallback(.invalidOutput))
}

// MARK: language guard -- a translation must never reach the paste

@Test func translatedReplyIsRejected() async {
    // Similar length, so it would pass the length gate; the language flip must catch it.
    let transport = MockTransport { _ in
        (cleanedReply("I just wanted to say that the new feature is finally done now."), 200)
    }
    let engine = CleanupEngine(config: CleanupConfig(), transport: transport)
    let result = await engine.cleanup(rawSentence)
    #expect(result.text == rawSentence)
    #expect(result.outcome == .fallback(.invalidOutput))
}

@Test func mixedLanguageCleanupPassesTheGuard() async {
    let raw = "ich hab den pull request gemerged aber die pipeline ist sozusagen failed also müssen wir den build nochmal äh triggern"
    let cleaned = "Ich hab den Pull Request gemerged, aber die Pipeline ist failed, also müssen wir den Build nochmal triggern."
    let transport = MockTransport { _ in (cleanedReply(cleaned), 200) }
    let engine = CleanupEngine(config: CleanupConfig(), transport: transport)
    let result = await engine.cleanup(raw)
    #expect(result.text == cleaned)
    #expect(result.outcome == .cleaned)
}

@Test func pureEnglishCleanupPassesTheGuard() async {
    let raw = "can you tell me what time it is because I think my äh my watch stopped working yesterday"
    let cleaned = "Can you tell me what time it is? Because I think my watch stopped working yesterday."
    let transport = MockTransport { _ in (cleanedReply(cleaned), 200) }
    let engine = CleanupEngine(config: CleanupConfig(), transport: transport)
    let result = await engine.cleanup(raw)
    #expect(result.text == cleaned)
    #expect(result.outcome == .cleaned)
}

@Test func qualityModelSendsThinkFalse() async throws {
    let transport = MockTransport { _ in (cleanedReply("Also ich wollte nur sagen, dass das neue Feature jetzt endlich fertig ist."), 200) }
    var config = CleanupConfig()
    config.useQualityModel = true
    config.qualityModel = "qwen3:30b-a3b"
    let engine = CleanupEngine(config: config, transport: transport)
    _ = await engine.cleanup(rawSentence)
    let body = try JSONSerialization.jsonObject(with: #require(transport.requests.first?.httpBody)) as! [String: Any]
    #expect(body["model"] as? String == "qwen3:30b-a3b")
    #expect(body["think"] as? Bool == false)
}

// MARK: fallbacks -- never throw, always raw text back

@Test func transportErrorFallsBackToRaw() async {
    let transport = MockTransport { _ in throw URLError(.cannotConnectToHost) }
    let engine = CleanupEngine(config: CleanupConfig(), transport: transport)
    let result = await engine.cleanup(rawSentence)
    #expect(result.text == rawSentence)
    #expect(result.outcome == .fallback(.transport))
}

@Test func httpErrorStatusFallsBackToRaw() async {
    let transport = MockTransport { _ in (Data("boom".utf8), 500) }
    let engine = CleanupEngine(config: CleanupConfig(), transport: transport)
    let result = await engine.cleanup(rawSentence)
    #expect(result.text == rawSentence)
    #expect(result.outcome == .fallback(.transport))
}

@Test func slowReplyHitsTimeoutAndFallsBack() async {
    let transport = MockTransport { _ in
        try await Task.sleep(nanoseconds: 2_000_000_000)
        return (cleanedReply("zu spät"), 200)
    }
    var config = CleanupConfig()
    config.timeout = 0.05
    let engine = CleanupEngine(config: config, transport: transport)
    let start = Date()
    let result = await engine.cleanup(rawSentence)
    #expect(Date().timeIntervalSince(start) < 1.0)   // did not wait for the slow reply
    #expect(result.text == rawSentence)
    #expect(result.outcome == .fallback(.timeout))
}

@Test func emptyReplyFallsBackToRaw() async {
    let transport = MockTransport { _ in (cleanedReply("   "), 200) }
    let engine = CleanupEngine(config: CleanupConfig(), transport: transport)
    let result = await engine.cleanup(rawSentence)
    #expect(result.text == rawSentence)
    #expect(result.outcome == .fallback(.invalidOutput))
}

@Test func tooShortReplyFailsLengthValidation() async {
    let transport = MockTransport { _ in (cleanedReply("Ok."), 200) }
    let engine = CleanupEngine(config: CleanupConfig(), transport: transport)
    let result = await engine.cleanup(rawSentence)   // reply is <40% of the input length
    #expect(result.text == rawSentence)
    #expect(result.outcome == .fallback(.invalidOutput))
}

@Test func tooLongReplyFailsLengthValidation() async {
    let padded = String(repeating: "bla ", count: 200)
    let transport = MockTransport { _ in (cleanedReply(padded), 200) }
    let engine = CleanupEngine(config: CleanupConfig(), transport: transport)
    let result = await engine.cleanup(rawSentence)   // reply is >160% of the input length
    #expect(result.text == rawSentence)
    #expect(result.outcome == .fallback(.invalidOutput))
}

@Test func lostSentinelFailsValidation() async {
    let raw = "so der code ist jetzt äh fertig ⟦S:gold⟧ und ich push das gleich alles hoch"
    let transport = MockTransport { _ in
        (cleanedReply("So, der Code ist jetzt fertig und ich push das gleich alles hoch."), 200)
    }
    let engine = CleanupEngine(config: CleanupConfig(), transport: transport)
    let result = await engine.cleanup(raw, sentinels: ["⟦S:gold⟧"])
    #expect(result.text == raw)
    #expect(result.outcome == .fallback(.invalidOutput))
}

@Test func survivingSentinelPassesValidation() async {
    let raw = "so der code ist jetzt äh fertig ⟦S:gold⟧ und ich push das gleich alles hoch"
    let cleaned = "So, der Code ist jetzt fertig ⟦S:gold⟧ und ich push das gleich alles hoch."
    let transport = MockTransport { _ in (cleanedReply(cleaned), 200) }
    let engine = CleanupEngine(config: CleanupConfig(), transport: transport)
    let result = await engine.cleanup(raw, sentinels: ["⟦S:gold⟧"])
    #expect(result.text == cleaned)
    #expect(result.outcome == .cleaned)
}

@Test func thinkBlockIsStrippedBeforeValidation() async {
    let cleaned = "Also ich wollte nur sagen, dass das neue Feature jetzt endlich fertig ist."
    let envelope = "{\"cleaned\": \"\(cleaned)\"}"
    let transport = MockTransport { _ in (chatReply("<think>hmm, fillers…</think>\n\(envelope)"), 200) }
    let engine = CleanupEngine(config: CleanupConfig(), transport: transport)
    let result = await engine.cleanup(rawSentence)
    #expect(result.text == cleaned)
    #expect(result.outcome == .cleaned)
}

// MARK: health check

@Test func healthReadyWhenModelPresent() async {
    let transport = MockTransport { _ in (tagsReply(["qwen3:30b-a3b", "qwen3:4b-instruct"]), 200) }
    let engine = CleanupEngine(config: CleanupConfig(), transport: transport)
    #expect(await engine.healthCheck() == .ready)
}

@Test func healthReportsMissingModel() async {
    let transport = MockTransport { _ in (tagsReply(["llama3.1:8b"]), 200) }
    let engine = CleanupEngine(config: CleanupConfig(), transport: transport)
    #expect(await engine.healthCheck() == .modelMissing("qwen3:4b-instruct"))
}

@Test func healthReportsOllamaDown() async {
    let transport = MockTransport { _ in throw URLError(.cannotConnectToHost) }
    let engine = CleanupEngine(config: CleanupConfig(), transport: transport)
    #expect(await engine.healthCheck() == .down)
}
