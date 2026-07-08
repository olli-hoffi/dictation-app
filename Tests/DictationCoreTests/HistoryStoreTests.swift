// HistoryStore (M5): 30-day dictation history as JSONL (raw + cleaned + timing). Best effort,
// never fatal: a broken line is skipped, a full disk must not crash a dictation.
import Foundation
import Testing
@testable import DictationCore

private func tempDir() -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("dictation-history-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func entry(_ raw: String, cleaned: String? = nil, daysAgo: Double = 0) -> HistoryEntry {
    HistoryEntry(timestamp: Date(timeIntervalSinceNow: -daysAgo * 86_400),
                 raw: raw, cleaned: cleaned, language: "de",
                 audioSeconds: 10, asrSeconds: 0.9, cleanupSeconds: 0.7, totalSeconds: 1.7)
}

@Test func appendThenRecentReturnsEntry() {
    let store = HistoryStore(directory: tempDir(), retentionDays: 30)
    store.append(entry("hallo welt das ist ein test", cleaned: "Hallo Welt, das ist ein Test."))
    let recent = store.recent(5)
    #expect(recent.count == 1)
    #expect(recent.first?.raw == "hallo welt das ist ein test")
    #expect(recent.first?.cleaned == "Hallo Welt, das ist ein Test.")
}

@Test func recentIsNewestFirstAndLimited() {
    let store = HistoryStore(directory: tempDir(), retentionDays: 30)
    for i in 1...5 { store.append(entry("diktat nummer \(i)")) }
    let recent = store.recent(3)
    #expect(recent.count == 3)
    #expect(recent.first?.raw == "diktat nummer 5")
    #expect(recent.last?.raw == "diktat nummer 3")
}

@Test func pruneDropsEntriesPastRetention() {
    let store = HistoryStore(directory: tempDir(), retentionDays: 30)
    store.append(entry("uralt", daysAgo: 45))
    store.append(entry("frisch"))
    store.prune()
    let recent = store.recent(10)
    #expect(recent.count == 1)
    #expect(recent.first?.raw == "frisch")
}

@Test func corruptLinesAreSkipped() throws {
    let dir = tempDir()
    let store = HistoryStore(directory: dir, retentionDays: 30)
    store.append(entry("gültig eins"))
    let handle = try FileHandle(forWritingTo: dir.appendingPathComponent("history.jsonl"))
    handle.seekToEndOfFile()
    handle.write(Data("kein json hier\n".utf8))
    try handle.close()
    store.append(entry("gültig zwei"))
    let recent = store.recent(10)
    #expect(recent.count == 2)
    #expect(recent.first?.raw == "gültig zwei")
}

@Test func deleteAllRemovesTheHistory() {
    let store = HistoryStore(directory: tempDir(), retentionDays: 30)
    store.append(entry("weg damit"))
    store.deleteAll()
    #expect(store.recent(10).isEmpty)
}
