import Foundation
import AVFoundation
import DictationCore

/// Microphone capture for the dictation loop (PRD "Audio-Pipeline").
///
/// Taps the input node in its native format (~48 kHz), converts each buffer to the ASR contract
/// (16 kHz mono Float32) and feeds two sinks: a RAM accumulator handed to the transcriber on stop,
/// and a per-buffer CAF crash-net on disk so no error below `blocked` ever loses audio. The engine
/// is prepared at init so trigger-to-first-sample is near zero (the provisionalPTT path needs that).
///
/// Runs entirely on the main thread except the tap callback, which only converts + appends under
/// a lock and returns. Not the M3 state machine; just enough state to be safe.
final class AudioRecorder {

    enum RecorderError: Error, CustomStringConvertible {
        case alreadyRecording
        case noInputDevice
        case engineStartFailed(String)
        case converterUnavailable

        var description: String {
            switch self {
            case .alreadyRecording: return "already recording"
            case .noInputDevice: return "no audio input device"
            case .engineStartFailed(let s): return "audio engine failed to start: \(s)"
            case .converterUnavailable: return "cannot convert input format to 16 kHz mono"
            }
        }
    }

    /// Where the crash-net CAF files live. Rotation keeps the newest `keepCount`.
    static let recordingsDir = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("dictation-os/recordings", isDirectory: true)
    static let crashNetURL = recordingsDir.appendingPathComponent("last.caf")
    private static let keepCount = 3

    /// Hard cap so a forgotten toggle cannot record forever (PRD default: 4 min).
    var maxDuration: TimeInterval = 240
    /// Fired on the main thread when the cap is hit; the owner should stop + process.
    var onMaxDuration: (() -> Void)?
    /// Fired on the main thread when the input device changes mid-recording (AirPods gone).
    var onConfigurationChange: (() -> Void)?
    /// v2: smoothed 0...1 mic level for the recording indicator, delivered on the main thread at
    /// ~25 Hz while recording (and 0 once on stop). Computed off the buffers we already convert.
    var onLevel: ((Float) -> Void)?

    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var samples: [Float] = []
    private var converter: AVAudioConverter?
    private var crashNetFile: AVAudioFile?
    private var recording = false
    private var maxDurationWork: DispatchWorkItem?
    private var configObserver: NSObjectProtocol?
    // v2 level metering (touched only on the audio thread inside consume()).
    private var levelMeter = AudioLevelMeter()
    private var lastLevelEmit: TimeInterval = 0

    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: AudioContract.sampleRate,
        channels: AVAudioChannelCount(AudioContract.channelCount),
        interleaved: false)!

    init() {
        // Warm the engine graph so start() is instant when the first trigger lands. prepare() on
        // an engine whose graph has no nodes raises an ObjC exception (AVAudioEngineGraph
        // Initialize: inputNode != nullptr || outputNode != nullptr), so touch inputNode first;
        // accessing the property instantiates the input side without starting capture (no TCC).
        _ = engine.inputNode
        engine.prepare()
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            guard let self, self.recording else { return }
            NSLog("[audio] input configuration changed mid-recording; finishing with what we have")
            self.onConfigurationChange?()
        }
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
    }

    var isRecording: Bool { recording }

    /// Seconds captured so far (16 kHz clock).
    var capturedDuration: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return Double(samples.count) / AudioContract.sampleRate
    }

    func start() throws {
        guard !recording else { throw RecorderError.alreadyRecording }

        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw RecorderError.noInputDevice
        }
        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw RecorderError.converterUnavailable
        }
        self.converter = converter

        lock.lock(); samples.removeAll(keepingCapacity: true); lock.unlock()
        levelMeter = AudioLevelMeter(); lastLevelEmit = 0

        // Crash-net: rotate previous takes, then open last.caf in the ASR contract format so a
        // recovered file replays as the exact transcriber input.
        rotateCrashNet()
        crashNetFile = try? AVAudioFile(forWriting: Self.crashNetURL,
                                        settings: targetFormat.settings,
                                        commonFormat: .pcmFormatFloat32,
                                        interleaved: false)
        if crashNetFile == nil {
            NSLog("[audio] crash-net file could not be opened (continuing RAM-only)")
        }

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            self?.consume(buffer)
        }

        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            crashNetFile = nil
            throw RecorderError.engineStartFailed(error.localizedDescription)
        }
        recording = true

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.recording else { return }
            NSLog("[audio] max duration (\(Int(self.maxDuration)) s) reached; auto-stopping")
            self.onMaxDuration?()
        }
        maxDurationWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + maxDuration, execute: work)

        NSLog("[audio] recording started (input \(Int(inputFormat.sampleRate)) Hz x\(inputFormat.channelCount))")
    }

    /// Stop and return everything captured, 16 kHz mono Float32. The crash-net file stays on disk
    /// until the owner confirms a successful insert (`discardCrashNet()`).
    @discardableResult
    func stop() -> [Float] {
        guard recording else { return [] }
        recording = false
        onLevel?(0)   // ring settles to idle
        maxDurationWork?.cancel()
        maxDurationWork = nil

        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engine.prepare()   // ready for the next trigger
        crashNetFile = nil // closes the CAF
        converter = nil

        lock.lock(); defer { lock.unlock() }
        let captured = samples
        samples = []
        NSLog("[audio] recording stopped: %.1f s captured", Double(captured.count) / AudioContract.sampleRate)
        return captured
    }

    /// Stop and drop everything (the fn-tap-under-threshold path). Crash-net removed too.
    func discard() {
        _ = stop()
        discardCrashNet()
    }

    /// Delete last.caf after a successful insert (history stores text only).
    func discardCrashNet() {
        try? FileManager.default.removeItem(at: Self.crashNetURL)
    }

    /// Load the crash-net CAF back as transcriber input (it is written in the contract format,
    /// 16 kHz mono Float32, so this is a plain read). Nil if there is no saved recording.
    static func loadCrashNet() -> [Float]? {
        guard let file = try? AVAudioFile(forReading: crashNetURL),
              file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil,
              let channel = buffer.floatChannelData
        else { return nil }
        return Array(UnsafeBufferPointer(start: channel[0], count: Int(buffer.frameLength)))
    }

    // MARK: tap side (audio thread)

    private func consume(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        let ratio = AudioContract.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

        var fed = false
        var convError: NSError?
        let status = converter.convert(to: out, error: &convError) { _, inputStatus in
            if fed { inputStatus.pointee = .noDataNow; return nil }
            fed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, convError == nil, let channel = out.floatChannelData else { return }

        lock.lock()
        samples.append(contentsOf: UnsafeBufferPointer(start: channel[0], count: Int(out.frameLength)))
        lock.unlock()

        // Per-buffer disk write: the crash-net exists from the first buffer on.
        try? crashNetFile?.write(from: out)

        // v2: feed the indicator's voice-reactive ring off the buffer we already converted,
        // throttled to ~25 Hz and delivered on the main thread.
        if let onLevel {
            let level = levelMeter.push(
                Array(UnsafeBufferPointer(start: channel[0], count: Int(out.frameLength))))
            let now = Date().timeIntervalSinceReferenceDate
            if now - lastLevelEmit >= 0.04 {
                lastLevelEmit = now
                DispatchQueue.main.async { onLevel(level) }
            }
        }
    }

    // MARK: crash-net rotation (keep the newest 3)

    private func rotateCrashNet() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.recordingsDir, withIntermediateDirectories: true)
        // last.caf -> last-1.caf -> last-2.caf; the oldest falls off.
        let slots = [Self.crashNetURL,
                     Self.recordingsDir.appendingPathComponent("last-1.caf"),
                     Self.recordingsDir.appendingPathComponent("last-2.caf")]
        try? fm.removeItem(at: slots[Self.keepCount - 1])
        for i in stride(from: Self.keepCount - 2, through: 0, by: -1) where fm.fileExists(atPath: slots[i].path) {
            try? fm.moveItem(at: slots[i], to: slots[i + 1])
        }
    }
}
