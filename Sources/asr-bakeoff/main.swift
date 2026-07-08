// asr-bakeoff -- M0 decision CLI.
//
// Runs Oliver's real voice recordings through the candidate ASR engines and reports transcript +
// wall-time side by side, so the default engine is chosen on numbers, not guesses.
//
// Usage:
//   asr-bakeoff --probe                     # toolchain/SDK probe only
//   asr-bakeoff <recordings-dir>            # run every available engine over the .wav files
//   asr-bakeoff <recordings-dir> --engines parakeet,whisperkit
//   asr-bakeoff <recordings-dir> --out report.md
import Foundation
import AVFoundation
import Speech
import DictationCore

// MARK: - toolchain probe (kept from the hello-world step)

func printProbe() {
    let os = ProcessInfo.processInfo.operatingSystemVersion
    print("== asr-bakeoff toolchain probe ==")
    print("DictationCore version : \(DictationCore.version)")
    #if swift(>=6.2)
    print("Swift language mode   : >= 6.2")
    #else
    print("Swift language mode   : < 6.2 (update Command Line Tools)")
    #endif
    print("macOS runtime         : \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
    if #available(macOS 26.0, *) {
        print("macOS 26 SDK APIs     : available (SpeechAnalyzer reachable)")
    } else {
        print("macOS 26 SDK APIs     : NOT available")
    }
    print("AVFoundation          : linked (\(AVAudioEngine.self))")
    print("Speech framework      : linked (\(SFSpeechRecognizer.self))")
}

// MARK: - engine registry

func makeEngine(_ key: String) -> (any Transcriber)? {
    switch key.lowercased() {
    case "parakeet":   return ParakeetEngine()
    case "whisperkit": return WhisperKitEngine()
    case "apple":      return AppleSpeechEngine()
    default:           return nil
    }
}

let allEngineKeys = ["parakeet", "whisperkit", "apple"]

// MARK: - results model

struct EngineRun {
    let engineName: String
    let transcript: String
    let language: String?
    let wallTime: Double
    let error: String?
}

struct FileResult {
    let file: String
    let duration: Double
    var runs: [EngineRun]
}

func fmt(_ d: Double, _ places: Int = 2) -> String {
    String(format: "%.\(places)f", d)
}

// MARK: - bake-off

func runBakeoff(dir: String, engineKeys: [String], outPath: String) async {
    let dirURL = URL(fileURLWithPath: dir, isDirectory: true)
    let fm = FileManager.default
    guard let items = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil) else {
        print("error: cannot read directory \(dir)"); exit(1)
    }
    let wavs = items
        .filter { ["wav", "aiff", "aif", "m4a", "caf"].contains($0.pathExtension.lowercased()) }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    guard !wavs.isEmpty else {
        print("error: no audio files (.wav/.aiff/.m4a/.caf) in \(dir)"); exit(1)
    }
    print("Found \(wavs.count) recording(s) in \(dir)\n")

    // Warm up each engine once (loads/downloads the model). Time it; drop engines that fail.
    var engines: [(key: String, engine: any Transcriber)] = []
    var warmupTimes: [String: Double] = [:]
    for key in engineKeys {
        guard let engine = makeEngine(key) else { print("  ! unknown engine '\(key)', skipping"); continue }
        print("Warming up \(engine.name) ...")
        let t0 = Date()
        do {
            try await engine.warmUp()
            let dt = Date().timeIntervalSince(t0)
            warmupTimes[engine.name] = dt
            engines.append((key, engine))
            print("  ready in \(fmt(dt))s\n")
        } catch {
            print("  ! failed to load (\(error)) -- excluded from the bake-off\n")
        }
    }
    guard !engines.isEmpty else { print("error: no engines could be loaded"); exit(1) }

    // Run every file through every loaded engine.
    var results: [FileResult] = []
    for wav in wavs {
        let name = wav.lastPathComponent
        let samples: [Float]
        do { samples = try loadSamples16kMono(from: wav) }
        catch { print("  ! \(name): \(error) -- skipped"); continue }
        let dur = durationSeconds(samples)
        print("▶ \(name)  (\(fmt(dur, 1))s audio)")

        var runs: [EngineRun] = []
        for (_, engine) in engines {
            let t0 = Date()
            do {
                let transcript = try await engine.transcribe(samples: samples)
                let dt = Date().timeIntervalSince(t0)
                runs.append(EngineRun(engineName: engine.name, transcript: transcript.text,
                                      language: transcript.language, wallTime: dt, error: nil))
                let rtf = dur > 0 ? dt / dur : 0
                let preview = transcript.text.count > 80 ? String(transcript.text.prefix(80)) + "…" : transcript.text
                print("   \(fmt(dt))s  (RTF \(fmt(rtf))) [\(engine.name)]  \(preview)")
            } catch {
                let dt = Date().timeIntervalSince(t0)
                runs.append(EngineRun(engineName: engine.name, transcript: "", language: nil,
                                      wallTime: dt, error: "\(error)"))
                print("   ERROR [\(engine.name)]: \(error)")
            }
        }
        results.append(FileResult(file: name, duration: dur, runs: runs))
        print("")
    }

    writeReport(results: results, engines: engines.map { $0.engine.name },
                warmupTimes: warmupTimes, outPath: outPath, dir: dir)
    printSummary(results: results, engines: engines.map { $0.engine.name })
}

// MARK: - reporting

func printSummary(results: [FileResult], engines: [String]) {
    print(String(repeating: "=", count: 60))
    print("SUMMARY (mean wall-time and RTF per engine)\n")
    for engine in engines {
        var times: [Double] = []
        var rtfs: [Double] = []
        for r in results {
            if let run = r.runs.first(where: { $0.engineName == engine }), run.error == nil {
                times.append(run.wallTime)
                if r.duration > 0 { rtfs.append(run.wallTime / r.duration) }
            }
        }
        guard !times.isEmpty else { print("  \(engine): no successful runs"); continue }
        let meanT = times.reduce(0, +) / Double(times.count)
        let meanR = rtfs.reduce(0, +) / Double(max(rtfs.count, 1))
        print("  \(engine)")
        print("     mean \(fmt(meanT))s   RTF \(fmt(meanR))   (n=\(times.count))")
    }
    print("")
}

func writeReport(results: [FileResult], engines: [String], warmupTimes: [String: Double], outPath: String, dir: String) {
    var md = "# ASR bake-off results\n\n"
    md += "Recordings from: `\(dir)`\n\n"
    md += "## Warm-up (model load) time\n\n"
    for e in engines { md += "- \(e): \(fmt(warmupTimes[e] ?? 0))s\n" }
    md += "\n## Per-recording timing\n\n"
    md += "| File | Audio s |"
    for e in engines { md += " \(e) s | RTF |" }
    md += "\n|---|---|"
    for _ in engines { md += "---|---|" }
    md += "\n"
    for r in results {
        md += "| \(r.file) | \(fmt(r.duration, 1)) |"
        for e in engines {
            if let run = r.runs.first(where: { $0.engineName == e }) {
                if run.error == nil {
                    let rtf = r.duration > 0 ? run.wallTime / r.duration : 0
                    md += " \(fmt(run.wallTime)) | \(fmt(rtf)) |"
                } else { md += " ERR | ERR |" }
            } else { md += " - | - |" }
        }
        md += "\n"
    }
    md += "\n## Transcripts\n\n"
    for r in results {
        md += "### \(r.file)  (\(fmt(r.duration, 1))s)\n\n"
        for e in engines {
            if let run = r.runs.first(where: { $0.engineName == e }) {
                let langTag = run.language.map { " _(lang: \($0))_" } ?? ""
                if run.error == nil {
                    md += "- **\(e)**\(langTag): \(run.transcript.isEmpty ? "_(empty)_" : run.transcript)\n"
                } else {
                    md += "- **\(e)**: ERROR \(run.error ?? "")\n"
                }
            }
        }
        md += "\n"
    }
    let outURL = URL(fileURLWithPath: outPath)
    do {
        try md.write(to: outURL, atomically: true, encoding: .utf8)
        print("Report written: \(outPath)\n")
    } catch {
        print("! could not write report to \(outPath): \(error)\n")
    }
}

// MARK: - entry

let rawArgs = Array(CommandLine.arguments.dropFirst())

if rawArgs.isEmpty || rawArgs.contains("--help") || rawArgs.contains("-h") {
    printProbe()
    print("""

    usage:
      asr-bakeoff --probe
      asr-bakeoff <recordings-dir> [--engines parakeet,whisperkit,apple] [--out report.md]
    """)
    exit(0)
}

if rawArgs.contains("--probe") {
    printProbe()
    exit(0)
}

// parse positional dir + flags
var dir: String?
var engineKeys = allEngineKeys
var outPath: String?
var i = 0
while i < rawArgs.count {
    let a = rawArgs[i]
    switch a {
    case "--engines":
        i += 1
        if i < rawArgs.count { engineKeys = rawArgs[i].split(separator: ",").map { String($0) } }
    case "--out":
        i += 1
        if i < rawArgs.count { outPath = rawArgs[i] }
    default:
        if dir == nil { dir = a }
    }
    i += 1
}

guard let dir else { print("error: no recordings directory given"); exit(1) }
let report = outPath ?? (dir as NSString).appendingPathComponent("bakeoff-results.md")
await runBakeoff(dir: dir, engineKeys: engineKeys, outPath: report)
