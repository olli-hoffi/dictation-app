import Foundation

/// M5 snippet engine (PRD "Snippet-Engine"): deterministic fuzzy matching of voice snippets on
/// the raw transcript, no LLM involved. Whole-utterance matches skip the cleanup entirely;
/// inline matches travel through the cleanup as ⟦S:id⟧ sentinels the LLM must pass through
/// unchanged (the CleanupEngine validates survival and falls back to raw text otherwise, so an
/// expansion can never be eaten or rewritten).

public struct Snippet: Codable, Equatable, Sendable {
    public var id: String
    public var trigger: String
    public var aliases: [String]
    public var expansion: String
    /// Per-snippet similarity override; nil uses the config-wide threshold.
    public var threshold: Double?

    public init(id: String, trigger: String, aliases: [String] = [], expansion: String,
                threshold: Double? = nil) {
        self.id = id
        self.trigger = trigger
        self.aliases = aliases
        self.expansion = expansion
        self.threshold = threshold
    }

    enum CodingKeys: String, CodingKey { case id, trigger, aliases, expansion, threshold }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        trigger = try c.decode(String.self, forKey: .trigger)
        aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        expansion = try c.decode(String.self, forKey: .expansion)
        threshold = try c.decodeIfPresent(Double.self, forKey: .threshold)
    }
}

public struct SnippetConfig: Codable, Equatable, Sendable {
    public var snippets: [Snippet]
    public var matchThreshold: Double

    public init(snippets: [Snippet] = [], matchThreshold: Double = 0.82) {
        self.snippets = snippets
        self.matchThreshold = matchThreshold
    }

    enum CodingKeys: String, CodingKey { case snippets, matchThreshold }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        snippets = try c.decodeIfPresent([Snippet].self, forKey: .snippets) ?? []
        matchThreshold = try c.decodeIfPresent(Double.self, forKey: .matchThreshold) ?? 0.82
    }
}

public enum InlinePart: Equatable, Sendable {
    case text(String)
    case expansion(id: String, expansion: String)
}

public enum SnippetOutcome: Equatable, Sendable {
    case none
    case whole(id: String, expansion: String)
    case inline(parts: [InlinePart])
}

public struct SnippetEngine: Sendable {
    public let config: SnippetConfig

    public init(config: SnippetConfig) {
        self.config = config
    }

    public func match(_ raw: String) -> SnippetOutcome {
        guard !config.snippets.isEmpty else { return .none }
        let tokens = Self.tokenize(raw)
        guard !tokens.isEmpty else { return .none }

        // Whole utterance first (PRD): the entire normalized transcript ≈ a trigger.
        let whole = tokens.map(\.normalized).joined(separator: " ")
        var bestWhole: (score: Double, snippet: Snippet)?
        for snippet in config.snippets {
            let threshold = snippet.threshold ?? config.matchThreshold
            for variant in [snippet.trigger] + snippet.aliases {
                let score = Self.similarity(whole, Self.normalizePhrase(variant))
                if score >= threshold, score > (bestWhole?.score ?? 0) {
                    bestWhole = (score, snippet)
                }
            }
        }
        if let bestWhole {
            return .whole(id: bestWhole.snippet.id, expansion: bestWhole.snippet.expansion)
        }

        // Inline: token-window scan, window sized k-1...k+1 around each variant's token count.
        struct Candidate { let score: Double; let start: Int; let end: Int; let snippet: Snippet }
        var candidates: [Candidate] = []
        for snippet in config.snippets {
            let threshold = snippet.threshold ?? config.matchThreshold
            for variant in [snippet.trigger] + snippet.aliases {
                let normVariant = Self.normalizePhrase(variant)
                let k = max(1, normVariant.split(separator: " ").count)
                for width in max(1, k - 1)...(k + 1) {
                    guard width <= tokens.count else { continue }
                    for start in 0...(tokens.count - width) {
                        let window = tokens[start..<(start + width)].map(\.normalized).joined(separator: " ")
                        let score = Self.similarity(window, normVariant)
                        if score >= threshold {
                            candidates.append(Candidate(score: score, start: start, end: start + width, snippet: snippet))
                        }
                    }
                }
            }
        }
        guard !candidates.isEmpty else { return .none }

        // Best score wins on overlap (PRD); accepted matches are then applied in text order.
        var accepted: [Candidate] = []
        for candidate in candidates.sorted(by: { $0.score > $1.score }) {
            if !accepted.contains(where: { candidate.start < $0.end && $0.start < candidate.end }) {
                accepted.append(candidate)
            }
        }
        accepted.sort { $0.start < $1.start }

        var parts: [InlinePart] = []
        var cursor = raw.startIndex
        for match in accepted {
            let spanStart = tokens[match.start].range.lowerBound
            let spanEnd = tokens[match.end - 1].range.upperBound
            let before = raw[cursor..<spanStart].trimmingCharacters(in: .whitespacesAndNewlines)
            if !before.isEmpty { parts.append(.text(before)) }
            parts.append(.expansion(id: match.snippet.id, expansion: match.snippet.expansion))
            cursor = spanEnd
        }
        let after = raw[cursor...].trimmingCharacters(in: .whitespacesAndNewlines)
        if !after.isEmpty { parts.append(.text(after)) }
        return .inline(parts: parts)
    }

    // MARK: normalization + similarity

    private struct Token {
        let range: Range<String.Index>
        let normalized: String
    }

    /// Tokens with their ranges in the ORIGINAL string (needed to cut inline spans precisely).
    /// Tokens that normalize to nothing (pure punctuation) are dropped.
    private static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var index = text.startIndex
        while index < text.endIndex {
            while index < text.endIndex, text[index].isWhitespace { index = text.index(after: index) }
            guard index < text.endIndex else { break }
            let start = index
            while index < text.endIndex, !text[index].isWhitespace { index = text.index(after: index) }
            let normalized = normalizeToken(String(text[start..<index]))
            if !normalized.isEmpty {
                tokens.append(Token(range: start..<index, normalized: normalized))
            }
        }
        return tokens
    }

    /// lowercase + NFKC + strip punctuation + number-word folding (PRD normalization).
    static func normalizeToken(_ token: String) -> String {
        let folded = token.precomposedStringWithCompatibilityMapping.lowercased()
        let scalars = folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        let cleaned = String(String.UnicodeScalarView(scalars))
        return numberWords[cleaned] ?? cleaned
    }

    static func normalizePhrase(_ phrase: String) -> String {
        phrase.split(whereSeparator: \.isWhitespace)
            .map { normalizeToken(String($0)) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static let numberWords: [String: String] = [
        "null": "0", "eins": "1", "zwei": "2", "drei": "3", "vier": "4", "fünf": "5",
        "sechs": "6", "sieben": "7", "acht": "8", "neun": "9", "zehn": "10", "elf": "11",
        "zwölf": "12",
        "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5",
        "six": "6", "seven": "7", "eight": "8", "nine": "9", "ten": "10", "eleven": "11",
        "twelve": "12",
    ]

    /// Normalized Damerau-Levenshtein similarity (optimal string alignment variant).
    static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        let left = Array(a), right = Array(b)
        if left.isEmpty || right.isEmpty { return 0 }
        var d = Array(repeating: Array(repeating: 0, count: right.count + 1), count: left.count + 1)
        for i in 0...left.count { d[i][0] = i }
        for j in 0...right.count { d[0][j] = j }
        for i in 1...left.count {
            for j in 1...right.count {
                let cost = left[i - 1] == right[j - 1] ? 0 : 1
                d[i][j] = Swift.min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1, j > 1, left[i - 1] == right[j - 2], left[i - 2] == right[j - 1] {
                    d[i][j] = Swift.min(d[i][j], d[i - 2][j - 2] + 1)
                }
            }
        }
        let distance = d[left.count][right.count]
        return 1 - Double(distance) / Double(Swift.max(left.count, right.count))
    }

    // MARK: sentinel plumbing

    public static func sentinel(for id: String) -> String { "⟦S:\(id)⟧" }

    /// The transcript that goes INTO the cleanup: matched spans replaced by their sentinels.
    public static func sentinelText(for parts: [InlinePart]) -> String {
        parts.map { part in
            switch part {
            case .text(let text): return text
            case .expansion(let id, _): return sentinel(for: id)
            }
        }.joined(separator: " ")
    }

    /// sentinel token -> expansion, for the cleanup's survival validation and final composition.
    public static func sentinels(for parts: [InlinePart]) -> [String: String] {
        var map: [String: String] = [:]
        for case .expansion(let id, let expansion) in parts {
            map[sentinel(for: id)] = expansion
        }
        return map
    }

    /// Replace surviving sentinels in the cleaned text with their expansions.
    public static func compose(_ cleaned: String, sentinels: [String: String]) -> String {
        var result = cleaned
        for (sentinel, expansion) in sentinels {
            result = result.replacingOccurrences(of: sentinel, with: expansion)
        }
        return result
    }

    /// The no-cleanup path (cleanup off, too short, or failed): raw text with expansions inline.
    public static func composeRaw(_ parts: [InlinePart]) -> String {
        parts.map { part in
            switch part {
            case .text(let text): return text
            case .expansion(_, let expansion): return expansion
            }
        }.joined(separator: " ")
    }
}
