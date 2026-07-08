import Foundation
import AppKit
import DictationCore

/// Drives the dictation loop off the DictationCore state machine (M3). All transitions live in
/// the unit-tested `DictationMachine`; this class interprets its effects against the real world
/// (recorder, WhisperKit, paste, notices) and renders the current state into the menu bar.
/// Runs on the main thread; async pipeline results hop back via @MainActor tasks.
final class AppCoordinator {

    private var machine = DictationMachine()
    private let recorder = AudioRecorder()
    // v2 fast mode: both engines are held; `activeKind` selects which one runs. WhisperKit is the
    // accuracy default; Parakeet is the opt-in speed engine.
    private let whisperKit = WhisperKitEngine()
    private lazy var parakeet = ParakeetEngine()
    private var activeKind: ASREngineKind = .whisperKit
    private var warmedKinds: Set<ASREngineKind> = []
    private var engine: any Transcriber { activeKind == .parakeet ? parakeet : whisperKit }
    private let inserter = TextInserter()
    private let notifier = Notifier()
    private let indicator = FloatingIndicator()
    private let menu: MenuBarController

    /// Fail-open control (PRD: in blocked/error states the taps pass everything through).
    var onFailOpenChange: ((Bool) -> Void)?
    /// Ask the delegate to re-create the event taps; returns success (used while blocked).
    var onRetryTaps: (() -> Bool)?

    private var engineReady = false
    private var engineLoadFailed = false
    private var warmUpTask: Task<Void, Error>?
    private var lastTranscriptText: String?
    private var pendingTranscript: Transcript?
    private var errorClearWork: DispatchWorkItem?
    private var blockedPollTimer: Timer?
    private var degradedMessage: String?

    // cleanup (M4): local Ollama polish with hard raw-text fallback
    private let cleanupEngine = CleanupEngine()
    private var cleanupConfig = CleanupConfig()
    private var cleanupEnabled = true
    private var cleanupAvailable = false
    private var cleanupDegraded = false
    private var cleanupFallbackNoticeShown = false
    private var lastRawTranscriptText: String?

    // settings + snippets + history (M5)
    static let appSupportDir = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("dictation-os", isDirectory: true)
    static let configURL = appSupportDir.appendingPathComponent("config.json")
    static let snippetsURL = appSupportDir.appendingPathComponent("snippets.json")
    private var settings = Settings()
    private var snippetEngine = SnippetEngine(config: SnippetConfig())
    private var historyStore: HistoryStore?
    private var configWatcher: DirectoryWatcher?
    private var pendingParts: [InlinePart]?
    private var historyRawText: String?
    /// The delegate applies trigger settings to the event taps (which it owns).
    var onTriggerSettings: ((Settings.Trigger) -> Void)?

    // timing (stop -> ASR done -> [cleanup ->] inserted)
    private var stoppedAt: Date?
    private var asrDoneAt: Date?
    private var audioSeconds: Double = 0
    private var lastCleanupSeconds: Double?

    private var asrTimeout: TimeInterval = 15
    private let errorAutoClear: TimeInterval = 10
    private var cleanupMinWords = 5

    init(menu: MenuBarController) {
        self.menu = menu
        recorder.onMaxDuration = { [weak self] in self?.process(.maxDurationReached) }
        // v2: stream the mic level to the indicator's voice-reactive ring. The recorder only emits
        // while recording (and 0 on stop); the ring itself only shows in the recording state.
        recorder.onLevel = { [weak self] level in self?.indicator.level(level) }
        recorder.onConfigurationChange = { [weak self] in
            // The input configuration changed mid-recording: either the device went away or the
            // microphone permission was revoked. Map to the right event (PRD error table).
            guard let self else { return }
            if PermissionCenter.check().microphone {
                self.process(.inputDeviceChanged)
            } else {
                self.process(.micUnavailable)
            }
        }
    }

    /// Load config.json + snippets.json (writing editable defaults on first launch), apply them,
    /// and watch the directory for live reloads.
    func bootstrapConfiguration() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.appSupportDir, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: Self.configURL.path) {
            try? SettingsStore.save(Settings(), to: Self.configURL)
            NSLog("[config] wrote default config.json")
        }
        if !fm.fileExists(atPath: Self.snippetsURL.path) {
            let sample = SnippetConfig(snippets: [
                Snippet(id: "gold", trigger: "slash gold", aliases: ["schrägstrich gold"],
                        expansion: "Viele Grüße\nOliver"),
            ])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? (try? encoder.encode(sample))?.write(to: Self.snippetsURL, options: .atomic)
            NSLog("[config] wrote sample snippets.json (edit it to add your snippets)")
        }
        reloadConfiguration(initial: true)
        configWatcher = DirectoryWatcher(directory: Self.appSupportDir,
                                         files: [Self.configURL, Self.snippetsURL]) { [weak self] in
            self?.reloadConfiguration(initial: false)
        }
    }

    private func reloadConfiguration(initial: Bool) {
        let (loaded, status) = SettingsStore.load(from: Self.configURL)
        let snippetConfig: SnippetConfig
        if let data = try? Data(contentsOf: Self.snippetsURL),
           let parsed = try? JSONDecoder().decode(SnippetConfig.self, from: data) {
            snippetConfig = parsed
        } else {
            // Corrupt snippets file: keep the last good config (PRD), just report it.
            snippetConfig = snippetEngine.config
            if !initial { NSLog("[config] snippets.json unreadable — keeping the last good snippets") }
        }
        let settingsChanged = loaded != settings
        let snippetsChanged = snippetConfig != snippetEngine.config
        guard initial || settingsChanged || snippetsChanged else { return }

        if status == .corrupt { NSLog("[config] config.json corrupt — using defaults until fixed") }
        let modelSwitched = loaded.cleanup.fastModel != settings.cleanup.fastModel
            || loaded.cleanup.qualityModel != settings.cleanup.qualityModel
            || loaded.cleanup.useQualityModel != settings.cleanup.useQualityModel
        // v2: an external edit to config.json's asr.engine switches the live engine too. (A menu
        // toggle already switched directly and this reload is a no-op via the equality guard above.)
        let engineSwitched = ASREngineKind(configValue: loaded.asr.engine) != activeKind
        settings = loaded
        snippetEngine = SnippetEngine(config: snippetConfig)
        apply(settings)
        if !initial {
            NSLog("[config] reloaded (settings \(settingsChanged ? "changed" : "same"), snippets \(snippetsChanged ? "changed" : "same"))")
            if modelSwitched { refreshCleanupHealth(warm: true) }
            if engineSwitched { switchEngine(to: ASREngineKind(configValue: settings.asr.engine)) }
        }
    }

    private func apply(_ settings: Settings) {
        recorder.maxDuration = TimeInterval(settings.audio.maxDurationSec)
        asrTimeout = TimeInterval(settings.asr.timeoutSec)
        cleanupEnabled = settings.cleanup.enabled
        cleanupMinWords = settings.cleanup.minWords
        cleanupConfig.fastModel = settings.cleanup.fastModel
        cleanupConfig.qualityModel = settings.cleanup.qualityModel
        cleanupConfig.useQualityModel = settings.cleanup.useQualityModel
        cleanupConfig.timeout = TimeInterval(settings.cleanup.timeoutSec)
        cleanupConfig.minWords = settings.cleanup.minWords
        historyStore = settings.history.enabled
            ? HistoryStore(directory: Self.appSupportDir, retentionDays: settings.history.days)
            : nil
        historyStore?.prune()
        onTriggerSettings?(settings.trigger)
        publishCleanupMenuState()
        publishEngineMenuState()
        NSLog("[config] applied — snippets: \(snippetEngine.config.snippets.count), cleanup \(cleanupEnabled ? "on" : "off") (\(cleanupConfig.activeModel)), history \(settings.history.enabled ? "\(settings.history.days)d" : "off")")
    }

    private func persistSettings() {
        try? SettingsStore.save(settings, to: Self.configURL)
    }

    /// Warm the active ASR engine at launch, then health-check cleanup. Dictations triggered before
    /// warm-up finishes wait for it; a failure surfaces error(asr) and the menu explains the fix.
    func start() {
        activeKind = ASREngineKind(configValue: settings.asr.engine)
        warmActiveEngine()
        refreshCleanupHealth(warm: true)
    }

    /// Warm the active engine (model load + any dummy inference). Sets engineReady when done and
    /// records the kind as warmed so switching back to it later is instant.
    private func warmActiveEngine() {
        let kind = activeKind
        let active = engine
        engineReady = false
        engineLoadFailed = false
        let task = Task { try await active.warmUp() }
        warmUpTask = task
        Task { @MainActor [weak self] in
            do {
                try await task.value
                self?.engineReady = true
                self?.warmedKinds.insert(kind)
                NSLog("[asr] \(kind) warm (model loaded)")
            } catch {
                self?.engineLoadFailed = true
                NSLog("[asr] \(kind) warm-up FAILED: \(error)")
                self?.notifier.post(title: "Dictation OS: speech engine failed to load",
                                    body: "Check the ASR model files (run scripts/install-models.sh), then relaunch.")
            }
            self?.render()
        }
        render()
    }

    /// Switch the active ASR engine (v2 fast mode). An already-warmed engine swaps in instantly; a
    /// cold one is warmed first (menu shows "warming up ASR…"). An in-flight dictation keeps the
    /// engine it captured at task start, so nothing is lost.
    private func switchEngine(to kind: ASREngineKind) {
        guard kind != activeKind else { return }
        NSLog("[asr] switching to \(kind)")
        activeKind = kind
        if warmedKinds.contains(kind) {
            engineReady = true
            engineLoadFailed = false
            NSLog("[asr] \(kind) already warm — active")
            publishEngineMenuState()
            render()
        } else {
            publishEngineMenuState()
            warmActiveEngine()
        }
    }

    /// Health-check Ollama and warm the active cleanup model (PRD: check at launch and on model
    /// switch; the app never pulls models itself).
    private func refreshCleanupHealth(warm: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.cleanupEngine.setConfig(self.cleanupConfig)
            let health = await self.cleanupEngine.healthCheck()
            switch health {
            case .ready:
                self.cleanupAvailable = true
                NSLog("[cleanup] ready — model \(self.cleanupConfig.activeModel)")
                if warm {
                    await self.cleanupEngine.warmUp()
                    NSLog("[cleanup] model warm (keep_alive \(self.cleanupConfig.keepAlive))")
                }
            case .modelMissing(let model):
                self.cleanupAvailable = false
                NSLog("[cleanup] model \(model) missing — raw text only (run scripts/install-models.sh)")
            case .down:
                self.cleanupAvailable = false
                NSLog("[cleanup] Ollama not reachable — raw text only")
            }
            self.publishCleanupMenuState()
        }
    }

    private func publishCleanupMenuState() {
        menu.setCleanup(enabled: cleanupEnabled,
                        quality: cleanupConfig.useQualityModel,
                        available: cleanupAvailable)
    }

    func toggleCleanup() {
        settings.cleanup.enabled.toggle()
        cleanupEnabled = settings.cleanup.enabled
        persistSettings()
        NSLog("[cleanup] user toggled cleanup \(cleanupEnabled ? "ON" : "OFF")")
        publishCleanupMenuState()
    }

    func toggleQualityModel() {
        settings.cleanup.useQualityModel.toggle()
        cleanupConfig.useQualityModel = settings.cleanup.useQualityModel
        persistSettings()
        NSLog("[cleanup] user switched to \(cleanupConfig.activeModel)")
        refreshCleanupHealth(warm: true)
    }

    /// v2 fast mode: flip between WhisperKit (accuracy) and Parakeet (speed), persist to config, and
    /// switch the live engine. Off by default; documented trade-off (Parakeet mis-hears DE+EN terms).
    func toggleFastMode() {
        let target: ASREngineKind = activeKind == .parakeet ? .whisperKit : .parakeet
        settings.asr.engine = target == .parakeet ? "parakeet" : "whisperkit"
        persistSettings()
        NSLog("[asr] user toggled fast mode \(target == .parakeet ? "ON (Parakeet)" : "OFF (WhisperKit)")")
        switchEngine(to: target)
    }

    private func publishEngineMenuState() {
        menu.setFastMode(on: activeKind == .parakeet)
    }

    // MARK: history (M5)

    func recentHistory(_ n: Int) -> [HistoryEntry] {
        historyStore?.recent(n) ?? []
    }

    func copyHistoryText(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        menu.setState("history entry copied — press Cmd+V", symbol: "doc.on.clipboard")
    }

    func deleteHistory() {
        historyStore?.deleteAll()
        NSLog("[history] deleted on user request")
        menu.setState("history deleted", symbol: "mic")
    }

    var isBlockedOrErrored: Bool {
        switch machine.state {
        case .blocked, .error: return true
        default: return false
        }
    }

    // MARK: event intake (main thread)

    func handle(_ event: TriggerEvent) {
        switch event {
        case .toggle: process(.toggleTriggered)
        case .pttProvisional: process(.fnDown)
        case .pttConfirmed: process(.fnHoldConfirmed)
        case .pttEndedAsHold: process(.fnUpAfterHold)
        case .pttEndedAsTap: process(.fnUpAsTap)
        case .tapReenabled, .tapEscalation: break // watchdog housekeeping, logged by the delegate
        }
    }

    func copyLastTranscript() {
        guard let text = lastTranscriptText else {
            menu.setState("no transcript yet", symbol: "mic")
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        menu.setState("last transcript copied — press Cmd+V", symbol: "doc.on.clipboard")
        NSLog("[loop] last transcript re-copied to clipboard (\(text.count) chars)")
    }

    func retryLastRecording() {
        process(.retryLastRequested)
    }

    /// Permission re-check, called at launch, on wake, on menu open, and by the blocked poll.
    /// Enters/leaves `blocked` as reality changes; never crashes on revocation (PRD).
    func reviewPermissions() {
        let status = PermissionCenter.check()
        switch machine.state {
        case .blocked(.microphone):
            if status.microphone { process(.permissionsRestored) }
        case .blocked(.inputMonitoring):
            if onRetryTaps?() == true { process(.permissionsRestored) }
        case .idle:
            // Only an explicit denial blocks; "undetermined" means the first-launch system
            // prompt is still pending and must not flash a blocked state.
            if PermissionCenter.microphoneDenied { process(.micUnavailable) }
        default:
            break // never interrupt an active dictation from a background re-check
        }
        menu.setPermissions(status)
    }

    func reportTapsFailed() {
        process(.tapsUnavailable)
    }

    // MARK: the machine loop

    private func process(_ event: DictationEvent) {
        let before = machine.state
        let effects = machine.handle(event)
        if machine.state != before {
            NSLog("[state] \(before) --\(event)--> \(machine.state)")
        }
        for effect in effects { perform(effect) }
        stateDidChange(from: before)
        render()
    }

    private func perform(_ effect: DictationEffect) {
        switch effect {
        case .startRecording:
            startRecording()
        case .stopRecordingAndTranscribe:
            stopAndTranscribe()
        case .stopRecordingKeepAudio:
            _ = recorder.stop()   // crash-net stays on disk for the retry path
        case .discardRecording:
            recorder.discard()
        case .insert:
            insertPendingTranscript()
        case .startCleanup:
            runCleanup()
        case .retryFromCrashNet:
            retryFromCrashNet()
        case .discardCrashNet:
            recorder.discardCrashNet()
        case .scheduleErrorAutoClear:
            scheduleErrorAutoClear()
        case .notify(let notice):
            deliver(notice)
        }
    }

    private func stateDidChange(from before: DictationState) {
        guard machine.state != before else { return }
        onFailOpenChange?(isBlockedOrErrored)
        switch machine.state {
        case .blocked(let reason):
            startBlockedPoll()
            // Self-heal after a TCC reset: if macOS would prompt again, ask right away so the
            // user just clicks Allow and the poll picks the grant up.
            if reason == .microphone, PermissionCenter.microphoneUndetermined {
                PermissionCenter.requestMicrophone { [weak self] _ in self?.reviewPermissions() }
            }
        default:
            stopBlockedPoll()
        }
    }

    // MARK: effect implementations

    private func startRecording() {
        degradedMessage = nil
        // Usage-site permission re-check (PRD): the machine already moved to recording;
        // a missing mic sends it straight on to blocked, audio-safe.
        guard PermissionCenter.check().microphone else {
            process(.micUnavailable)
            return
        }
        do {
            try recorder.start()
        } catch {
            NSLog("[loop] recorder failed to start: \(error)")
            process(.audioEngineFailed)
        }
    }

    private func stopAndTranscribe() {
        stoppedAt = Date()
        lastCleanupSeconds = nil
        let samples = recorder.stop()
        audioSeconds = Double(samples.count) / AudioContract.sampleRate
        guard audioSeconds > 0.3 else {
            process(.audioTooShort)
            return
        }
        transcribe(samples)
    }

    private func retryFromCrashNet() {
        guard let samples = AudioRecorder.loadCrashNet() else {
            NSLog("[loop] retry requested but no crash-net recording exists")
            process(.transcriptEmpty)
            menu.setState("no saved recording to retry", symbol: "mic")
            return
        }
        stoppedAt = Date()
        lastCleanupSeconds = nil
        audioSeconds = Double(samples.count) / AudioContract.sampleRate
        NSLog("[loop] retrying crash-net recording (%.1f s)", audioSeconds)
        transcribe(samples)
    }

    private func transcribe(_ samples: [Float]) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.warmUpTask?.value
                var transcript = try await self.transcribeWithTimeout(samples, forcedLanguage: nil)
                // Session-3 finding: long mixed dictations occasionally get tagged with a wrong
                // language (fr) and transcribe worse. One forced re-run fixes it.
                if let language = transcript.language,
                   !self.settings.asr.allowedLanguages.isEmpty,
                   !self.settings.asr.allowedLanguages.contains(language) {
                    NSLog("[asr] detected '\(language)' outside \(self.settings.asr.allowedLanguages) — forced re-run as '\(self.settings.asr.fallbackLanguage)'")
                    transcript = try await self.transcribeWithTimeout(
                        samples, forcedLanguage: self.settings.asr.fallbackLanguage)
                }
                self.asrDoneAt = Date()
                self.route(transcript)
            } catch is CancellationError {
                self.process(.asrTimedOut)
            } catch TranscriberError.timedOut {
                self.process(.asrTimedOut)
            } catch {
                NSLog("[loop] transcription failed: \(error)")
                self.process(.asrFailed)
            }
        }
    }

    /// Decide what a fresh transcript becomes: a whole-utterance snippet (cleanup skipped, PRD),
    /// an inline-snippet sentinel pass through the cleanup, a plain cleanup, or a direct insert.
    private func route(_ transcript: Transcript) {
        guard !transcript.text.isEmpty else {
            process(.transcriptEmpty)
            return
        }
        historyRawText = transcript.text
        pendingParts = nil
        switch snippetEngine.match(transcript.text) {
        case .whole(let id, let expansion):
            NSLog("[snippet] whole-utterance '\(id)' — expansion inserted, cleanup skipped")
            pendingTranscript = Transcript(text: expansion, language: transcript.language)
            process(.transcriptReady)
        case .inline(let parts):
            let ids = parts.compactMap { if case .expansion(let id, _) = $0 { return id } else { return nil } }
            NSLog("[snippet] inline match: \(ids.joined(separator: ", "))")
            pendingParts = parts
            if cleanupEnabled && cleanupAvailable {
                pendingTranscript = Transcript(text: SnippetEngine.sentinelText(for: parts),
                                               language: transcript.language)
                process(.transcriptNeedsCleanup)
            } else {
                pendingTranscript = Transcript(text: SnippetEngine.composeRaw(parts),
                                               language: transcript.language)
                process(.transcriptReady)
            }
        case .none:
            pendingTranscript = transcript
            let words = transcript.text.split(whereSeparator: \.isWhitespace).count
            if cleanupEnabled && cleanupAvailable && words >= cleanupMinWords {
                process(.transcriptNeedsCleanup)
            } else {
                process(.transcriptReady)
            }
        }
    }

    private func transcribeWithTimeout(_ samples: [Float], forcedLanguage: String?) async throws -> Transcript {
        try await withThrowingTaskGroup(of: Transcript.self) { group in
            group.addTask { [engine] in
                try await engine.transcribe(samples: samples, forcedLanguage: forcedLanguage)
            }
            group.addTask { [asrTimeout] in
                try await Task.sleep(nanoseconds: UInt64(asrTimeout * 1_000_000_000))
                throw TranscriberError.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else {
                throw TranscriberError.engineFailed("no result")
            }
            return first
        }
    }

    private func runCleanup() {
        guard let transcript = pendingTranscript else {
            process(.cleanupFinished)
            return
        }
        let raw = transcript.text
        lastRawTranscriptText = historyRawText ?? raw
        // Inline snippets travel as sentinels; the engine validates their survival, and on ANY
        // fallback it returns the raw sentinel text -- so composing afterwards always yields the
        // expansions, cleaned or not. The LLM can never eat one (PRD).
        let sentinels = pendingParts.map { SnippetEngine.sentinels(for: $0) } ?? [:]
        let started = Date()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.cleanupEngine.cleanup(raw, sentinels: Array(sentinels.keys))
            self.lastCleanupSeconds = Date().timeIntervalSince(started)
            switch result.outcome {
            case .cleaned:
                self.cleanupDegraded = false
            case .skippedShort:
                break
            case .fallback(let reason):
                self.noteCleanupFallback(reason)
            }
            let final = sentinels.isEmpty
                ? result.text
                : SnippetEngine.compose(result.text, sentinels: sentinels)
            self.pendingParts = nil
            self.pendingTranscript = Transcript(text: final, language: transcript.language)
            self.process(.cleanupFinished)
        }
    }

    /// PRD error table: Ollama down / model missing / timeout falls through to inserting the raw
    /// text -- badge in the menu, one notification per session, never a blocked dictation.
    private func noteCleanupFallback(_ reason: CleanupFallbackReason) {
        cleanupDegraded = true
        NSLog("[cleanup] fallback to raw text (\(reason))")
        if !cleanupFallbackNoticeShown {
            cleanupFallbackNoticeShown = true
            notifier.post(title: "Dictation OS: cleanup unavailable",
                          body: "The raw transcript was inserted unpolished. Nothing is lost; check that Ollama is running.")
        }
    }

    private func insertPendingTranscript() {
        guard let transcript = pendingTranscript else {
            process(.insertCompleted)
            return
        }
        pendingTranscript = nil
        lastTranscriptText = transcript.text

        let outcome = inserter.insert(transcript.text)
        let insertedAt = Date()

        var asrSeconds: Double?
        var totalSeconds: Double?
        if let stoppedAt, let asrDoneAt {
            let asr = asrDoneAt.timeIntervalSince(stoppedAt)
            let total = insertedAt.timeIntervalSince(stoppedAt)
            asrSeconds = asr
            totalSeconds = total
            var timing = String(format: "%.1f s audio · ASR %.2f s", audioSeconds, asr)
            if let cleanupSeconds = lastCleanupSeconds {
                timing += String(format: " · cleanup %.2f s", cleanupSeconds)
            }
            timing += String(format: " · stop→insert %.2f s", total)
            menu.setTiming(timing)
            NSLog("[timing] \(timing) — \(transcript.language ?? "?"): \(transcript.text.prefix(80))")
        }

        historyStore?.append(HistoryEntry(
            raw: historyRawText ?? transcript.text,
            cleaned: transcript.text,
            language: transcript.language,
            audioSeconds: audioSeconds,
            asrSeconds: asrSeconds,
            cleanupSeconds: lastCleanupSeconds,
            totalSeconds: totalSeconds))

        if case .clipboardOnly(let reason) = outcome {
            degradedMessage = "copied — press Cmd+V (\(reason))"
            NSLog("[loop] degraded to clipboard: \(reason)")
        }
        process(.insertCompleted)
    }

    private func scheduleErrorAutoClear() {
        errorClearWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, case .error = self.machine.state else { return }
            self.process(.errorDisplayTimedOut)
        }
        errorClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + errorAutoClear, execute: work)
    }

    private func deliver(_ notice: Notice) {
        switch notice {
        case .maxDurationReached:
            notifier.post(title: "Dictation OS: maximum length reached", body: "Processing what was recorded.")
        case .deviceChanged:
            notifier.post(title: "Dictation OS: input device changed", body: "Processing what was recorded so far.")
        case .recordingSavedAfterError:
            notifier.post(title: "Dictation OS: transcription failed",
                          body: "Your recording is saved. Menu → \"Re-process last recording\".")
        case .audioFailed:
            notifier.post(title: "Dictation OS: audio error", body: "The recording could not be started.")
        case .microphoneBlocked:
            notifier.post(title: "Dictation OS: no microphone access",
                          body: "Menu → \"Open Microphone settings…\" to fix, dictation resumes automatically.")
        case .inputMonitoringBlocked:
            notifier.post(title: "Dictation OS: triggers unavailable",
                          body: "Grant Input Monitoring and Accessibility, then relaunch if needed.")
        }
    }

    // MARK: blocked poll (1 Hz, PRD onboarding-style live status while blocked)

    private func startBlockedPoll() {
        guard blockedPollTimer == nil else { return }
        blockedPollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.reviewPermissions()
        }
    }

    private func stopBlockedPoll() {
        blockedPollTimer?.invalidate()
        blockedPollTimer = nil
    }

    // MARK: state -> menu presentation

    private func render() {
        // The floating pill mirrors the loop phase (M6): red while audio runs, amber while the
        // dictation is being turned into text, gone otherwise.
        switch machine.state {
        case .recording, .provisionalPTT:
            indicator.show(.recording)
        case .transcribing, .cleaning, .inserting:
            indicator.show(.processing)
        default:
            indicator.show(.hidden)
        }
        switch machine.state {
        case .idle:
            if engineLoadFailed {
                menu.setState("speech engine failed — reinstall models, relaunch", symbol: "exclamationmark.triangle")
            } else if !engineReady {
                menu.setState("warming up ASR…", symbol: "hourglass")
            } else if let message = degradedMessage {
                menu.setState(message, symbol: "doc.on.clipboard")
            } else if cleanupEnabled && cleanupDegraded {
                menu.setState("idle · cleanup offline (raw text)", symbol: "mic")
            } else {
                menu.setState("idle", symbol: "mic")
            }
        case .provisionalPTT:
            menu.setState("ptt provisional (fn down)", symbol: "mic.badge.plus")
        case .recording(.toggle):
            menu.setState("recording (toggle)", symbol: "record.circle")
        case .recording(.ptt):
            menu.setState("recording (ptt)", symbol: "record.circle")
        case .transcribing:
            menu.setState(engineReady ? "transcribing…" : "transcribing… (waiting for ASR warm-up)",
                          symbol: "waveform")
        case .cleaning:
            menu.setState("cleaning…", symbol: "waveform")
        case .inserting:
            menu.setState("inserting…", symbol: "waveform")
        case .error(.asr), .error(.asrTimeout):
            menu.setState("ASR error — recording saved, retry in menu", symbol: "exclamationmark.triangle")
        case .error(.audio):
            menu.setState("audio error — could not record", symbol: "exclamationmark.triangle")
        case .blocked(.microphone):
            menu.setState("blocked — no microphone permission", symbol: "mic.slash")
        case .blocked(.inputMonitoring):
            menu.setState("blocked — triggers need permissions", symbol: "mic.slash")
        }
    }
}
