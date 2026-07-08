import Foundation

/// M5 history (PRD "HistoryStore"): dictations of the last N days as JSONL (raw + cleaned +
/// timing), local and deletable. Best effort everywhere: a full disk or a broken line must never
/// cost a dictation. Audio is NOT stored here (the crash-net handles audio until insert).

public struct HistoryEntry: Codable, Equatable, Sendable {
    public var timestamp: Date
    public var raw: String
    public var cleaned: String?
    public var language: String?
    public var audioSeconds: Double
    public var asrSeconds: Double?
    public var cleanupSeconds: Double?
    public var totalSeconds: Double?

    public init(timestamp: Date = Date(), raw: String, cleaned: String? = nil,
                language: String? = nil, audioSeconds: Double, asrSeconds: Double? = nil,
                cleanupSeconds: Double? = nil, totalSeconds: Double? = nil) {
        self.timestamp = timestamp
        self.raw = raw
        self.cleaned = cleaned
        self.language = language
        self.audioSeconds = audioSeconds
        self.asrSeconds = asrSeconds
        self.cleanupSeconds = cleanupSeconds
        self.totalSeconds = totalSeconds
    }
}

public final class HistoryStore: @unchecked Sendable {
    private let fileURL: URL
    private let retentionDays: Int
    private let lock = NSLock()

    public init(directory: URL, retentionDays: Int) {
        self.fileURL = directory.appendingPathComponent("history.jsonl")
        self.retentionDays = retentionDays
    }

    public func append(_ entry: HistoryEntry) {
        lock.withLock {
            guard let line = Self.encodeLine(entry) else { return }
            let fm = FileManager.default
            try? fm.createDirectory(at: fileURL.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
            if !fm.fileExists(atPath: fileURL.path) {
                fm.createFile(atPath: fileURL.path, contents: nil)
            }
            // Best effort: a full disk or unwritable file must never cost a dictation.
            guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        }
    }

    /// Newest first, at most n. Broken lines are skipped, never fatal.
    public func recent(_ n: Int) -> [HistoryEntry] {
        lock.withLock {
            readAll().suffix(n).reversed()
        }
    }

    /// Drop everything older than the retention window (called at launch and after appends).
    public func prune(now: Date = Date()) {
        lock.withLock {
            let cutoff = now.addingTimeInterval(-Double(retentionDays) * 86_400)
            let kept = readAll().filter { $0.timestamp >= cutoff }
            let data = kept.compactMap(Self.encodeLine).reduce(Data(), +)
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    public func deleteAll() {
        lock.withLock {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    // MARK: plumbing

    private func readAll() -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: fileURL),
              let text = String(data: data, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return text.split(separator: "\n").compactMap { line in
            try? decoder.decode(HistoryEntry.self, from: Data(line.utf8))
        }
    }

    private static func encodeLine(_ entry: HistoryEntry) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var data = try? encoder.encode(entry) else { return nil }
        data.append(0x0A)
        return data
    }
}
