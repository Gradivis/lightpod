import AVFoundation
@testable import LightPodCore
import Testing

private func tone(seconds: Double) -> [Float] {
    (0 ..< Int(seconds * 16_000)).map { 0.2 * sin(Float($0) * 2 * .pi * 220 / 16_000) }
}

private func silence(seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * 16_000)) }

@Test func interimTextLandsBeforeThePhraseCloses() {
    var segmenter = PhraseSegmenter()
    var events: [(PhraseEvent, Int)] = []
    let audio = tone(seconds: 1.2) + silence(seconds: 0.5)
    var at = 0
    while at < audio.count {
        let end = min(at + 1_600, audio.count)
        events += segmenter.append(Array(audio[at ..< end])).map { ($0, end) }
        at = end
    }
    let stop = Int(1.2 * 16_000)
    let pause = events.first { !$0.0.isFinal && $0.1 > stop }
    let final = events.first { $0.0.isFinal }
    #expect(events.contains { !$0.0.isFinal && $0.1 <= stop }, "an interim cut while still talking")
    #expect(pause.map { $0.1 - stop <= 3_200 } == true, "an interim cut within 200 ms of the stop")
    #expect(final.map { $0.1 - stop >= 4_800 } == true, "the phrase still closes on 300 ms of silence")
    #expect(Set(events.map(\.0.id)).count == 1)
}

@Test func recordingIsReadableWithoutAClose() async throws {
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lightpod-test-\(UUID().uuidString)")
    let recorder = try SessionRecorder(root: root)
    recorder.write(tone(seconds: 1), from: .me)
    recorder.saveTranscript("# test\n")
    // Wait for the queued writes without closing, as after a crash.
    try? await Task.sleep(for: .milliseconds(300))
    let file = try AVAudioFile(forReading: recorder.folder.appendingPathComponent("Me.caf"))
    #expect(file.length >= 15_000)
    #expect(FileManager.default.fileExists(atPath: recorder.folder.appendingPathComponent("transcript.md").path))
    recorder.close()
    try? FileManager.default.trashItem(at: root, resultingItemURL: nil)
}
