import Foundation
import AVFoundation
import DictationCore

enum AudioLoadError: Error, CustomStringConvertible {
    case cannotRead(String)
    case cannotAllocate
    case conversionFailed(String)

    var description: String {
        switch self {
        case .cannotRead(let s): return "cannot read audio: \(s)"
        case .cannotAllocate: return "cannot allocate audio buffer"
        case .conversionFailed(let s): return "audio conversion failed: \(s)"
        }
    }
}

/// Load any audio file and return 16 kHz mono Float32 samples (the ASR contract). Matches what the
/// production AudioRecorder will feed the engines, so bake-off numbers transfer to the real app.
func loadSamples16kMono(from url: URL) throws -> [Float] {
    let file: AVAudioFile
    do { file = try AVAudioFile(forReading: url) }
    catch { throw AudioLoadError.cannotRead("\(url.lastPathComponent): \(error.localizedDescription)") }

    let inputFormat = file.processingFormat
    guard let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: AudioContract.sampleRate,
        channels: AVAudioChannelCount(AudioContract.channelCount),
        interleaved: false
    ) else { throw AudioLoadError.cannotAllocate }

    guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
        throw AudioLoadError.conversionFailed("no converter from \(inputFormat) to 16k mono")
    }

    let frameCount = AVAudioFrameCount(file.length)
    guard frameCount > 0,
          let inputBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frameCount) else {
        throw AudioLoadError.cannotAllocate
    }
    do { try file.read(into: inputBuffer) }
    catch { throw AudioLoadError.cannotRead(error.localizedDescription) }

    let ratio = AudioContract.sampleRate / inputFormat.sampleRate
    let outCapacity = AVAudioFrameCount(Double(inputBuffer.frameLength) * ratio) + 4096
    guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
        throw AudioLoadError.cannotAllocate
    }

    var fed = false
    var convError: NSError?
    let status = converter.convert(to: outputBuffer, error: &convError) { _, inputStatus in
        if fed {
            inputStatus.pointee = .noDataNow
            return nil
        }
        fed = true
        inputStatus.pointee = .haveData
        return inputBuffer
    }
    if let convError { throw AudioLoadError.conversionFailed(convError.localizedDescription) }
    if status == .error { throw AudioLoadError.conversionFailed("converter returned .error") }

    guard let channelData = outputBuffer.floatChannelData else {
        throw AudioLoadError.conversionFailed("no float channel data")
    }
    return Array(UnsafeBufferPointer(start: channelData[0], count: Int(outputBuffer.frameLength)))
}

/// Wall-clock seconds of a 16 kHz sample array.
func durationSeconds(_ samples: [Float]) -> Double {
    Double(samples.count) / AudioContract.sampleRate
}

/// Write 16 kHz mono Float32 samples to a WAV file. Used by the Apple engine, which analyzes from
/// an AVAudioFile rather than a raw sample array.
func writeWav16kMono(samples: [Float], to url: URL) throws {
    guard !samples.isEmpty else { throw AudioLoadError.cannotAllocate }
    guard let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: AudioContract.sampleRate,
        channels: AVAudioChannelCount(AudioContract.channelCount),
        interleaved: false
    ) else { throw AudioLoadError.cannotAllocate }

    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else {
        throw AudioLoadError.cannotAllocate
    }
    buffer.frameLength = AVAudioFrameCount(samples.count)
    samples.withUnsafeBufferPointer { src in
        buffer.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
    }
    try file.write(from: buffer)
}
