import Foundation

/// The single source of truth for the dictation loop (PRD "State-Machine"). Pure Swift: the app
/// feeds events in, gets the new state plus effects out, and interprets the effects (start audio,
/// insert text, notify, ...). Serialization is the caller's job (the AppCoordinator runs on the
/// main thread). `cleaning` is reserved for M4 and `onboarding` for M6; neither is reachable yet.

public enum RecordingSource: Equatable, Sendable {
    case toggle, ptt
}

public enum BlockReason: Equatable, Sendable {
    case microphone
    case inputMonitoring
}

public enum FailureKind: Equatable, Sendable {
    case asr        // engine threw
    case asrTimeout // 15 s budget blown
    case audio      // recorder could not start / died
}

public enum DictationState: Equatable, Sendable {
    case idle
    case provisionalPTT
    case recording(RecordingSource)
    case transcribing
    case cleaning   // M4
    case inserting
    case error(FailureKind)
    case blocked(BlockReason)
}

public enum DictationEvent: Equatable, Sendable {
    // triggers
    case toggleTriggered
    case fnDown
    case fnHoldConfirmed
    case fnUpAfterHold
    case fnUpAsTap
    // recording lifecycle
    case maxDurationReached
    case inputDeviceChanged
    case audioEngineFailed
    case audioTooShort
    // pipeline results
    case transcriptReady
    case transcriptNeedsCleanup   // M4: app routes through the LLM cleanup stage
    case cleanupFinished          // cleanup never fails outward; fallback to raw is app-side
    case transcriptEmpty
    case asrFailed
    case asrTimedOut
    case insertCompleted
    // permissions + recovery
    case micUnavailable
    case tapsUnavailable
    case permissionsRestored
    case errorDisplayTimedOut
    case retryLastRequested
}

public enum Notice: Equatable, Sendable {
    case maxDurationReached
    case deviceChanged
    case recordingSavedAfterError
    case audioFailed
    case microphoneBlocked
    case inputMonitoringBlocked
}

public enum DictationEffect: Equatable, Sendable {
    case startRecording
    case stopRecordingAndTranscribe
    case stopRecordingKeepAudio
    case discardRecording
    case insert
    case startCleanup
    case retryFromCrashNet
    case discardCrashNet
    case scheduleErrorAutoClear
    case notify(Notice)
}

public struct DictationMachine: Equatable, Sendable {
    public private(set) var state: DictationState = .idle

    public init() {}

    /// One transition. Unknown (state, event) pairs are ignored by design (PRD: illegal
    /// transitions, e.g. a trigger during transcription, change nothing).
    @discardableResult
    public mutating func handle(_ event: DictationEvent) -> [DictationEffect] {
        switch (state, event) {

        // MARK: starting a dictation (from idle, or over a decayed error state)
        case (.idle, .toggleTriggered), (.error, .toggleTriggered):
            state = .recording(.toggle)
            return [.startRecording]
        case (.idle, .fnDown), (.error, .fnDown):
            state = .provisionalPTT
            return [.startRecording]
        case (.idle, .retryLastRequested), (.error, .retryLastRequested):
            state = .transcribing
            return [.retryFromCrashNet]

        // MARK: provisional PTT (audio already running, threshold not yet reached)
        case (.provisionalPTT, .fnHoldConfirmed):
            state = .recording(.ptt)
            return []
        case (.provisionalPTT, .fnUpAsTap):
            state = .idle
            return [.discardRecording]
        case (.provisionalPTT, .fnUpAfterHold):
            // Defensive: a hold-end without a seen confirm still means "dictate".
            state = .transcribing
            return [.stopRecordingAndTranscribe]

        // MARK: ending a recording
        case (.recording(.toggle), .toggleTriggered):
            state = .transcribing
            return [.stopRecordingAndTranscribe]
        case (.recording(.ptt), .fnUpAfterHold):
            state = .transcribing
            return [.stopRecordingAndTranscribe]
        case (.recording, .maxDurationReached), (.provisionalPTT, .maxDurationReached):
            state = .transcribing
            return [.stopRecordingAndTranscribe, .notify(.maxDurationReached)]
        case (.recording, .inputDeviceChanged), (.provisionalPTT, .inputDeviceChanged):
            state = .transcribing
            return [.stopRecordingAndTranscribe, .notify(.deviceChanged)]
        case (.recording, .audioEngineFailed), (.provisionalPTT, .audioEngineFailed):
            state = .error(.audio)
            return [.notify(.audioFailed), .scheduleErrorAutoClear]

        // MARK: transcription results
        case (.transcribing, .transcriptReady):
            state = .inserting
            return [.insert]
        case (.transcribing, .transcriptNeedsCleanup):
            state = .cleaning
            return [.startCleanup]
        case (.cleaning, .cleanupFinished):
            state = .inserting
            return [.insert]
        case (.transcribing, .transcriptEmpty), (.transcribing, .audioTooShort):
            state = .idle
            return [.discardCrashNet]
        case (.transcribing, .asrFailed):
            state = .error(.asr)
            return [.notify(.recordingSavedAfterError), .scheduleErrorAutoClear]
        case (.transcribing, .asrTimedOut):
            state = .error(.asrTimeout)
            return [.notify(.recordingSavedAfterError), .scheduleErrorAutoClear]

        // MARK: insertion
        case (.inserting, .insertCompleted):
            state = .idle
            return [.discardCrashNet]

        // MARK: errors decay, permissions block
        case (.error, .errorDisplayTimedOut):
            state = .idle
            return []
        case (.recording, .micUnavailable), (.provisionalPTT, .micUnavailable):
            state = .blocked(.microphone)
            return [.stopRecordingKeepAudio, .notify(.microphoneBlocked)]
        case (.idle, .micUnavailable), (.error, .micUnavailable):
            state = .blocked(.microphone)
            return [.notify(.microphoneBlocked)]
        case (.idle, .tapsUnavailable), (.error, .tapsUnavailable):
            state = .blocked(.inputMonitoring)
            return [.notify(.inputMonitoringBlocked)]
        case (.blocked, .permissionsRestored):
            state = .idle
            return []

        // MARK: everything else is ignored
        default:
            return []
        }
    }
}
