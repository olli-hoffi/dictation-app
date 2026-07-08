import Foundation

/// M5 settings (PRD "SettingsStore"): typed config, human-readable JSON at
/// `~/Library/Application Support/dictation-os/config.json`, tolerant loading -- a corrupt or
/// partial file can never break the app (defaults + a status the menu can show). Live reload is
/// the app's job (file watcher); this type owns the semantics.

public struct Settings: Codable, Equatable, Sendable {
    public struct Trigger: Codable, Equatable, Sendable {
        public var mouseButton: Int = 2
        public var holdThresholdMs: Int = 300
        public var consumeModifiedClicks: Bool = false
        public init() {}
    }
    public struct Audio: Codable, Equatable, Sendable {
        public var maxDurationSec: Int = 240
        public init() {}
    }
    public struct ASR: Codable, Equatable, Sendable {
        public var timeoutSec: Int = 15
        /// Whisper sometimes mis-detects the language of long mixed dictations (a real 104-s
        /// DE/EN dictation was tagged "fr"). Outside this list, one forced re-run happens.
        public var allowedLanguages: [String] = ["de", "en"]
        public var fallbackLanguage: String = "de"
        /// Which ASR engine to run: "whisperkit" (default, accuracy) or "parakeet" (v2 fast mode).
        public var engine: String = "whisperkit"
        public init() {}
    }
    public struct Cleanup: Codable, Equatable, Sendable {
        public var enabled: Bool = true
        public var useQualityModel: Bool = false
        public var fastModel: String = "qwen3:4b-instruct"
        public var qualityModel: String = "qwen3:30b-a3b"
        public var timeoutSec: Int = 5
        public var minWords: Int = 5
        public init() {}
    }
    public struct History: Codable, Equatable, Sendable {
        public var enabled: Bool = true
        public var days: Int = 30
        public init() {}
    }

    public var trigger = Trigger()
    public var audio = Audio()
    public var asr = ASR()
    public var cleanup = Cleanup()
    public var history = History()

    public init() {}
}

public enum SettingsLoadStatus: Equatable, Sendable {
    case loaded
    case missingFile
    case corrupt
}

public enum SettingsStore {
    public static func load(from url: URL) -> (Settings, SettingsLoadStatus) {
        guard let data = try? Data(contentsOf: url) else {
            return (Settings(), .missingFile)
        }
        guard let settings = try? JSONDecoder().decode(Settings.self, from: data) else {
            return (Settings(), .corrupt)
        }
        return (settings, .loaded)
    }

    public static func save(_ settings: Settings, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(settings)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}

// MARK: tolerant decoding -- every missing key falls back to its default, per field and section

extension Settings {
    private enum CodingKeys: String, CodingKey { case trigger, audio, asr, cleanup, history }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        trigger = try c.decodeIfPresent(Trigger.self, forKey: .trigger) ?? Trigger()
        audio = try c.decodeIfPresent(Audio.self, forKey: .audio) ?? Audio()
        asr = try c.decodeIfPresent(ASR.self, forKey: .asr) ?? ASR()
        cleanup = try c.decodeIfPresent(Cleanup.self, forKey: .cleanup) ?? Cleanup()
        history = try c.decodeIfPresent(History.self, forKey: .history) ?? History()
    }
}

extension Settings.Trigger {
    private enum CodingKeys: String, CodingKey { case mouseButton, holdThresholdMs, consumeModifiedClicks }

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mouseButton = try c.decodeIfPresent(Int.self, forKey: .mouseButton) ?? mouseButton
        holdThresholdMs = try c.decodeIfPresent(Int.self, forKey: .holdThresholdMs) ?? holdThresholdMs
        consumeModifiedClicks = try c.decodeIfPresent(Bool.self, forKey: .consumeModifiedClicks) ?? consumeModifiedClicks
    }
}

extension Settings.Audio {
    private enum CodingKeys: String, CodingKey { case maxDurationSec }

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        maxDurationSec = try c.decodeIfPresent(Int.self, forKey: .maxDurationSec) ?? maxDurationSec
    }
}

extension Settings.ASR {
    private enum CodingKeys: String, CodingKey { case timeoutSec, allowedLanguages, fallbackLanguage, engine }

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        timeoutSec = try c.decodeIfPresent(Int.self, forKey: .timeoutSec) ?? timeoutSec
        allowedLanguages = try c.decodeIfPresent([String].self, forKey: .allowedLanguages) ?? allowedLanguages
        fallbackLanguage = try c.decodeIfPresent(String.self, forKey: .fallbackLanguage) ?? fallbackLanguage
        // A wrong-typed value (e.g. a number) decodes to nil via try?, falling back to the default.
        engine = (try? c.decodeIfPresent(String.self, forKey: .engine) ?? engine) ?? engine
    }
}

extension Settings.Cleanup {
    private enum CodingKeys: String, CodingKey {
        case enabled, useQualityModel, fastModel, qualityModel, timeoutSec, minWords
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
        useQualityModel = try c.decodeIfPresent(Bool.self, forKey: .useQualityModel) ?? useQualityModel
        fastModel = try c.decodeIfPresent(String.self, forKey: .fastModel) ?? fastModel
        qualityModel = try c.decodeIfPresent(String.self, forKey: .qualityModel) ?? qualityModel
        timeoutSec = try c.decodeIfPresent(Int.self, forKey: .timeoutSec) ?? timeoutSec
        minWords = try c.decodeIfPresent(Int.self, forKey: .minWords) ?? minWords
    }
}

extension Settings.History {
    private enum CodingKeys: String, CodingKey { case enabled, days }

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
        days = try c.decodeIfPresent(Int.self, forKey: .days) ?? days
    }
}
