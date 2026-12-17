import AVFoundation
import Foundation
import LightPodCore

// lpbench <phrases-dir> <models-dir> [engine ...]
//   phrases-dir holds NN.wav plus phrases.txt (line N = reference for NN.wav, from 01).
// lpbench real <audio> <models-dir> <start-s> <end-s> <reference.txt>
//   streams a window of a real recording through the segmenter with parakeet-v3; WER against a reference text.
// lpbench devices
//   read-only: what LightPod sees of each audio device (formats, software volume, defaults, HQ picks). Records nothing.
let args = CommandLine.arguments
let chunk = 1_600 // 100 ms, the smallest buffer the microphone tap delivers

if args.count == 2, args[1] == "devices" {
    let hardware = CoreAudioHardware()
    print("default input: \(hardware.defaultDeviceUID(.input) ?? "none"), output: \(hardware.defaultDeviceUID(.output) ?? "none")")
    for device in hardware.devices() {
        print("\(device.name) [\(device.uid)] in \(device.inputChannels) out \(device.outputChannels)\(device.isHeadphones ? " headphones" : "")")
        if device.hasInput {
            let formats = hardware.inputFormats(uid: device.uid)
            print("  input volume: \(hardware.volume(uid: device.uid, .input).map { String(format: "%.2f", $0) } ?? "none (set on the device)")")
            print("  formats: \(formats.map(\.plainWords).joined(separator: " | "))")
            print("  High: \(HQLevel.high.masterFormat(from: formats)?.plainWords ?? "-"), Studio: \(HQLevel.studio.masterFormat(from: formats)?.plainWords ?? "-")")
        }
        if device.hasOutput {
            print("  output volume: \(hardware.volume(uid: device.uid, .output).map { String(format: "%.2f", $0) } ?? "none (set on the device)")")
        }
    }
    exit(0)
}

if args.count == 7, args[1] == "real" {
    let samples = try load16kMono(URL(fileURLWithPath: args[2]), from: Double(args[4])!, to: Double(args[5])!)
    let transcriber = try await Engine.parakeetV3.load(modelsDirectory: URL(fileURLWithPath: args[3]))
    _ = try await transcriber.transcribe(Array(samples.prefix(32_000)))
    let cuts = try await stream(samples, through: transcriber)
    let reference = normalised(try String(contentsOf: URL(fileURLWithPath: args[6]), encoding: .utf8))
    let hypothesis = normalised(cuts.filter(\.isFinal).map(\.text).joined(separator: " "))
    print("final text:\n\(cuts.filter(\.isFinal).map(\.text).joined(separator: " "))\n")
    print(String(format: "real %.0fs  phrases %d  WER %.1f%% (%d words)", Double(samples.count) / 16_000,
                 cuts.filter(\.isFinal).count, 100 * Double(editDistance(reference, hypothesis)) / Double(reference.count), reference.count))
    report(cuts)
    exit(0)
}

guard args.count >= 3 else {
    print("usage: lpbench <phrases-dir> <models-dir> [\(Engine.allCases.map(\.rawValue).joined(separator: "|")) ...]")
    exit(2)
}
let phrasesDir = URL(fileURLWithPath: args[1])
let modelsDir = URL(fileURLWithPath: args[2])
let engines = args.count > 3 ? args[3...].compactMap(Engine.init(rawValue:)) : Engine.allCases
let references = try String(contentsOf: phrasesDir.appendingPathComponent("phrases.txt"), encoding: .utf8)
    .split(separator: "\n").map(String.init)
let clips = try references.indices.map { try load16kMono(phrasesDir.appendingPathComponent(String(format: "%02d.wav", $0 + 1))) }

for engine in engines {
    let loadStart = ContinuousClock.now
    let transcriber = try await engine.load(modelsDirectory: modelsDir)
    let loadTime = ContinuousClock.now - loadStart
    _ = try await transcriber.transcribe(clips[0])

    var latencies: [Double] = []
    var errors = 0, words = 0, pauseErrors = 0
    var cuts: [Cut] = []
    for (clip, reference) in zip(clips, references) {
        let start = ContinuousClock.now
        let text = try await transcriber.transcribe(clip)
        latencies.append(milliseconds(ContinuousClock.now - start))
        let ref = normalised(reference)
        errors += editDistance(ref, normalised(text))
        words += ref.count
        if ref != normalised(text) { print("  [\(engine.rawValue)] \(text)") }

        let clipCuts = try await stream(clip + [Float](repeating: 0, count: 8_000), through: transcriber)
        cuts += clipCuts
        if let pause = clipCuts.first(where: \.atPause) { pauseErrors += editDistance(ref, normalised(pause.text)) }
    }
    let sorted = latencies.sorted()
    let audioSeconds = Double(clips.reduce(0) { $0 + $1.count }) / 16_000
    print(String(format: "%@  load %.1fs  per-phrase ms: median %.0f  p90 %.0f  max %.0f  RTFx %.0f  WER %.1f%%  pause-text WER %.1f%%",
                 engine.rawValue, milliseconds(loadTime) / 1000, sorted[sorted.count / 2], sorted[Int(Double(sorted.count) * 0.9)],
                 sorted.last!, audioSeconds / (latencies.reduce(0, +) / 1000), 100 * Double(errors) / Double(words),
                 100 * Double(pauseErrors) / Double(words)))
    report(cuts)
}

/// One segmenter cut, transcribed, with where in the audio it was cut and where the speaker had stopped.
struct Cut {
    let text: String
    let isFinal: Bool
    let atPause: Bool
    /// Speaker stopped -> text ready: audio waited after the stop plus the transcription time.
    let stopToTextMs: Double
}

/// Plays the samples through a fresh segmenter in 100 ms buffers, as the live capture does.
func stream(_ samples: [Float], through transcriber: any Transcriber) async throws -> [Cut] {
    var segmenter = PhraseSegmenter()
    var lastVoicedEnd = 0
    var cuts: [Cut] = []
    var start = 0
    while start < samples.count {
        let end = min(start + chunk, samples.count)
        let buffer = Array(samples[start ..< end])
        var f = start
        while f < end {
            let frame = samples[f ..< min(f + 320, end)]
            if (frame.reduce(0) { $0 + $1 * $1 } / Float(frame.count)).squareRoot() > 0.01 { lastVoicedEnd = f + frame.count }
            f += 320
        }
        for event in segmenter.append(buffer) {
            let began = ContinuousClock.now
            let text = try await transcriber.transcribe(event.samples)
            let ms = milliseconds(ContinuousClock.now - began)
            let atPause = lastVoicedEnd < end
            cuts.append(Cut(text: text, isFinal: event.isFinal, atPause: atPause,
                            stopToTextMs: Double(end - lastVoicedEnd) / 16 + ms))
        }
        start = end
    }
    return cuts
}

func report(_ cuts: [Cut]) {
    for (label, picked) in [("pause interim", cuts.filter { !$0.isFinal && $0.atPause }), ("final", cuts.filter(\.isFinal))] {
        let ms = picked.map(\.stopToTextMs).sorted()
        guard !ms.isEmpty else { continue }
        print(String(format: "  stop -> %@ text: median %.0f ms  p90 %.0f ms  max %.0f ms  (n=%d)",
                     label, ms[ms.count / 2], ms[Int(Double(ms.count) * 0.9)], ms.last!, ms.count))
    }
}

func milliseconds(_ d: Duration) -> Double {
    Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
}

func normalised(_ s: String) -> [String] {
    s.lowercased().components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted).joined()
        .split(whereSeparator: \.isWhitespace).map(String.init)
}

func editDistance(_ a: [String], _ b: [String]) -> Int {
    guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
    var row = Array(0 ... b.count)
    for i in 1 ... a.count {
        var previous = row[0]
        row[0] = i
        for j in 1 ... b.count {
            let current = row[j]
            row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
            previous = current
        }
    }
    return row[b.count]
}

func load16kMono(_ url: URL, from startSeconds: Double = 0, to endSeconds: Double? = nil) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let rate = file.processingFormat.sampleRate
    file.framePosition = AVAudioFramePosition(startSeconds * rate)
    let frames = AVAudioFrameCount(endSeconds.map { ($0 - startSeconds) * rate } ?? Double(file.length))
    let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
    try file.read(into: input, frameCount: frames)
    let converter = AVAudioConverter(from: file.processingFormat, to: target)!
    let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(frames) * 16_000 / rate) + 64)!
    var fed = false
    converter.convert(to: out, error: nil) { _, status in
        if fed { status.pointee = .endOfStream; return nil }
        fed = true
        status.pointee = .haveData
        return input
    }
    return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
}
