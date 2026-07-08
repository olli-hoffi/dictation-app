// The M3 state machine, tested transition by transition against the PRD ("State-Machine" section).
// The machine is pure: state + event -> new state + effects. The app interprets effects; nothing
// here touches AVFoundation, so every error path is provable in unit tests.
import Testing
@testable import DictationCore

// MARK: helpers

private func drive(_ machine: inout DictationMachine, _ events: [DictationEvent]) {
    for e in events { machine.handle(e) }
}

// MARK: happy path -- toggle

@Test func toggleStartsRecording() {
    var m = DictationMachine()
    let fx = m.handle(.toggleTriggered)
    #expect(m.state == .recording(.toggle))
    #expect(fx == [.startRecording])
}

@Test func secondToggleStopsAndTranscribes() {
    var m = DictationMachine()
    drive(&m, [.toggleTriggered])
    let fx = m.handle(.toggleTriggered)
    #expect(m.state == .transcribing)
    #expect(fx == [.stopRecordingAndTranscribe])
}

@Test func transcriptReadyMovesToInserting() {
    var m = DictationMachine()
    drive(&m, [.toggleTriggered, .toggleTriggered])
    let fx = m.handle(.transcriptReady)
    #expect(m.state == .inserting)
    #expect(fx == [.insert])
}

@Test func insertCompletedReturnsToIdleAndDropsCrashNet() {
    var m = DictationMachine()
    drive(&m, [.toggleTriggered, .toggleTriggered, .transcriptReady])
    let fx = m.handle(.insertCompleted)
    #expect(m.state == .idle)
    #expect(fx == [.discardCrashNet])
}

// MARK: happy path -- push-to-talk

@Test func fnDownStartsProvisionalPTTWithAudio() {
    var m = DictationMachine()
    let fx = m.handle(.fnDown)
    #expect(m.state == .provisionalPTT)
    #expect(fx == [.startRecording])   // audio runs from fn-down, before the threshold
}

@Test func fnHoldConfirmedPromotesToRecording() {
    var m = DictationMachine()
    drive(&m, [.fnDown])
    let fx = m.handle(.fnHoldConfirmed)
    #expect(m.state == .recording(.ptt))
    #expect(fx.isEmpty)
}

@Test func fnUpAfterHoldTranscribes() {
    var m = DictationMachine()
    drive(&m, [.fnDown, .fnHoldConfirmed])
    let fx = m.handle(.fnUpAfterHold)
    #expect(m.state == .transcribing)
    #expect(fx == [.stopRecordingAndTranscribe])
}

@Test func fnTapUnderThresholdDiscardsAudio() {
    var m = DictationMachine()
    drive(&m, [.fnDown])
    let fx = m.handle(.fnUpAsTap)
    #expect(m.state == .idle)
    #expect(fx == [.discardRecording])
}

// MARK: illegal transitions are ignored (state unchanged, no effects)

@Test func toggleDuringPTTRecordingIsIgnored() {
    var m = DictationMachine()
    drive(&m, [.fnDown, .fnHoldConfirmed])
    let fx = m.handle(.toggleTriggered)
    #expect(m.state == .recording(.ptt))
    #expect(fx.isEmpty)
}

@Test func fnDownDuringToggleRecordingIsIgnored() {
    var m = DictationMachine()
    drive(&m, [.toggleTriggered])
    let fx = m.handle(.fnDown)
    #expect(m.state == .recording(.toggle))
    #expect(fx.isEmpty)
}

@Test func triggersDuringTranscribingAreIgnored() {
    var m = DictationMachine()
    drive(&m, [.toggleTriggered, .toggleTriggered])
    for event in [DictationEvent.toggleTriggered, .fnDown, .fnHoldConfirmed, .fnUpAfterHold, .fnUpAsTap] {
        let fx = m.handle(event)
        #expect(m.state == .transcribing)
        #expect(fx.isEmpty)
    }
}

@Test func triggersDuringInsertingAreIgnored() {
    var m = DictationMachine()
    drive(&m, [.toggleTriggered, .toggleTriggered, .transcriptReady])
    let fx = m.handle(.toggleTriggered)
    #expect(m.state == .inserting)
    #expect(fx.isEmpty)
}

@Test func retryWhileTranscribingIsIgnored() {
    var m = DictationMachine()
    drive(&m, [.toggleTriggered, .toggleTriggered])
    let fx = m.handle(.retryLastRequested)
    #expect(m.state == .transcribing)
    #expect(fx.isEmpty)
}

// MARK: ASR failures -- audio is never lost below `blocked`

@Test func asrFailureShowsErrorAndKeepsRecording() {
    var m = DictationMachine()
    drive(&m, [.toggleTriggered, .toggleTriggered])
    let fx = m.handle(.asrFailed)
    #expect(m.state == .error(.asr))
    #expect(fx == [.notify(.recordingSavedAfterError), .scheduleErrorAutoClear])
}

@Test func asrTimeoutShowsErrorAndKeepsRecording() {
    var m = DictationMachine()
    drive(&m, [.toggleTriggered, .toggleTriggered])
    let fx = m.handle(.asrTimedOut)
    #expect(m.state == .error(.asrTimeout))
    #expect(fx == [.notify(.recordingSavedAfterError), .scheduleErrorAutoClear])
}

@Test func errorAutoClearsBackToIdle() {
    var m = DictationMachine()
    drive(&m, [.toggleTriggered, .toggleTriggered, .asrFailed])
    let fx = m.handle(.errorDisplayTimedOut)
    #expect(m.state == .idle)
    #expect(fx.isEmpty)
}

@Test func retryFromErrorReprocessesCrashNet() {
    var m = DictationMachine()
    drive(&m, [.toggleTriggered, .toggleTriggered, .asrFailed])
    let fx = m.handle(.retryLastRequested)
    #expect(m.state == .transcribing)
    #expect(fx == [.retryFromCrashNet])
}

@Test func retryFromIdleReprocessesCrashNet() {
    var m = DictationMachine()
    let fx = m.handle(.retryLastRequested)
    #expect(m.state == .transcribing)
    #expect(fx == [.retryFromCrashNet])
}

@Test func newDictationAllowedFromErrorState() {
    var m = DictationMachine()
    drive(&m, [.toggleTriggered, .toggleTriggered, .asrFailed])
    let fx = m.handle(.toggleTriggered)
    #expect(m.state == .recording(.toggle))
    #expect(fx == [.startRecording])
}

@Test func emptyTranscriptReturnsToIdle() {
    var m = DictationMachine()
    drive(&m, [.toggleTriggered, .toggleTriggered])
    let fx = m.handle(.transcriptEmpty)
    #expect(m.state == .idle)
    #expect(fx == [.discardCrashNet])
}

@Test func tooShortAudioReturnsToIdle() {
    var m = DictationMachine()
    drive(&m, [.toggleTriggered, .toggleTriggered])
    let fx = m.handle(.audioTooShort)
    #expect(m.state == .idle)
    #expect(fx == [.discardCrashNet])
}

@Test func audioEngineFailureDuringRecordingShowsError() {
    var m = DictationMachine()
    drive(&m, [.toggleTriggered])
    let fx = m.handle(.audioEngineFailed)
    #expect(m.state == .error(.audio))
    #expect(fx == [.notify(.audioFailed), .scheduleErrorAutoClear])
}

// MARK: recording interruptions

@Test func maxDurationAutoStopsAndProcesses() {
    var m = DictationMachine()
    drive(&m, [.toggleTriggered])
    let fx = m.handle(.maxDurationReached)
    #expect(m.state == .transcribing)
    #expect(fx == [.stopRecordingAndTranscribe, .notify(.maxDurationReached)])
}

@Test func deviceChangeMidRecordingProcessesWhatWasCaptured() {
    var m = DictationMachine()
    drive(&m, [.fnDown, .fnHoldConfirmed])
    let fx = m.handle(.inputDeviceChanged)
    #expect(m.state == .transcribing)
    #expect(fx == [.stopRecordingAndTranscribe, .notify(.deviceChanged)])
}

@Test func deviceChangeWhileIdleIsIgnored() {
    var m = DictationMachine()
    let fx = m.handle(.inputDeviceChanged)
    #expect(m.state == .idle)
    #expect(fx.isEmpty)
}

// MARK: blocked (missing permissions)

@Test func micUnavailableInIdleBlocks() {
    var m = DictationMachine()
    let fx = m.handle(.micUnavailable)
    #expect(m.state == .blocked(.microphone))
    #expect(fx == [.notify(.microphoneBlocked)])
}

@Test func micRevokedMidRecordingBlocksButKeepsAudio() {
    var m = DictationMachine()
    drive(&m, [.fnDown, .fnHoldConfirmed])
    let fx = m.handle(.micUnavailable)
    #expect(m.state == .blocked(.microphone))
    #expect(fx == [.stopRecordingKeepAudio, .notify(.microphoneBlocked)])
}

@Test func tapsUnavailableBlocksInputMonitoring() {
    var m = DictationMachine()
    let fx = m.handle(.tapsUnavailable)
    #expect(m.state == .blocked(.inputMonitoring))
    #expect(fx == [.notify(.inputMonitoringBlocked)])
}

@Test func permissionsRestoredUnblocks() {
    var m = DictationMachine()
    drive(&m, [.micUnavailable])
    let fx = m.handle(.permissionsRestored)
    #expect(m.state == .idle)
    #expect(fx.isEmpty)
}

@Test func triggersWhileBlockedAreIgnored() {
    var m = DictationMachine()
    drive(&m, [.micUnavailable])
    for event in [DictationEvent.toggleTriggered, .fnDown] {
        let fx = m.handle(event)
        #expect(m.state == .blocked(.microphone))
        #expect(fx.isEmpty)
    }
}

@Test func retryWhileBlockedIsIgnored() {
    var m = DictationMachine()
    drive(&m, [.micUnavailable])
    let fx = m.handle(.retryLastRequested)
    #expect(m.state == .blocked(.microphone))
    #expect(fx.isEmpty)
}

@Test func permissionsRestoredWhileIdleIsIgnored() {
    var m = DictationMachine()
    let fx = m.handle(.permissionsRestored)
    #expect(m.state == .idle)
    #expect(fx.isEmpty)
}

// MARK: cleaning route (M4) -- the app decides whether a transcript needs cleanup and emits
// transcriptNeedsCleanup instead of transcriptReady; cleanup always finishes (fallback to raw
// happens app-side), so cleaning has exactly one exit.

@Test func transcriptNeedingCleanupEntersCleaningState() {
    var m = DictationMachine()
    drive(&m, [.toggleTriggered, .toggleTriggered])
    let fx = m.handle(.transcriptNeedsCleanup)
    #expect(m.state == .cleaning)
    #expect(fx == [.startCleanup])
}

@Test func cleanupFinishedMovesToInserting() {
    var m = DictationMachine()
    drive(&m, [.toggleTriggered, .toggleTriggered, .transcriptNeedsCleanup])
    let fx = m.handle(.cleanupFinished)
    #expect(m.state == .inserting)
    #expect(fx == [.insert])
}

@Test func triggersDuringCleaningAreIgnored() {
    var m = DictationMachine()
    drive(&m, [.toggleTriggered, .toggleTriggered, .transcriptNeedsCleanup])
    for event in [DictationEvent.toggleTriggered, .fnDown, .fnUpAfterHold, .retryLastRequested] {
        let fx = m.handle(event)
        #expect(m.state == .cleaning)
        #expect(fx.isEmpty)
    }
}

@Test func fullCycleWithCleanupEndsIdle() {
    var m = DictationMachine()
    drive(&m, [.fnDown, .fnHoldConfirmed, .fnUpAfterHold,
               .transcriptNeedsCleanup, .cleanupFinished, .insertCompleted])
    #expect(m.state == .idle)
}

// MARK: full-cycle sanity

@Test func fullPTTCycleEndsIdle() {
    var m = DictationMachine()
    drive(&m, [.fnDown, .fnHoldConfirmed, .fnUpAfterHold, .transcriptReady, .insertCompleted])
    #expect(m.state == .idle)
}
