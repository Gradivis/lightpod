import AVFoundation
import Foundation
@testable import LightPodCore
import Testing

private func scratchRoot() -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lightpod-test-\(UUID().uuidString)")
}

private func samples(in url: URL) throws -> Int {
    Int(try AVAudioFile(forReading: url).length)
}

// MARK: Pause

@Test func pausingLeavesThePauseOutOfEveryFileAndClosesThePhrase() throws {
    let root = scratchRoot()
    defer { try? FileManager.default.trashItem(at: root, resultingItemURL: nil) }
    let recorder = try SessionRecorder(root: root, speakers: [.me, .guest])
    let pipeline = Pipeline()
    pipeline.begin(recorder, at: 100)
    let speech = [Float](repeating: 0.5, count: 8_000)
    _ = pipeline.feed(speech, from: .me, at: 100.5)
    _ = pipeline.feed(speech, from: .guest, at: 100.5)

    let flushed = pipeline.pause(at: 100.5)
    #expect(flushed.contains { $0.speaker == .me && $0.event.isFinal }, "the phrase under way is finished, not left hanging")
    #expect(pipeline.pause(at: 101).isEmpty, "a second pause does nothing")
    #expect(pipeline.feed(speech, from: .me, at: 105).isEmpty, "nothing is transcribed while paused")
    _ = pipeline.feed(speech, from: .guest, at: 105)
    #expect((pipeline.read().levels[.me] ?? 0) > 0, "the meters keep running while paused")
    pipeline.interrupted()

    pipeline.resume(at: 110)
    _ = pipeline.feed([Float](repeating: 0.5, count: 1_600), from: .me, at: 110.1)
    pipeline.end(at: 110.1)
    recorder.close()
    #expect(try samples(in: recorder.folder.appendingPathComponent("Me.caf")) == 9_600,
            "neither the paused audio nor silence for the pause is written, so a mic change during it adds no gap")
    #expect(try samples(in: recorder.folder.appendingPathComponent("Guest.caf")) == 8_000)
}

@Test func stoppingWhilePausedDoesNotPadThePause() throws {
    let root = scratchRoot()
    defer { try? FileManager.default.trashItem(at: root, resultingItemURL: nil) }
    let recorder = try SessionRecorder(root: root, speakers: [.me])
    let pipeline = Pipeline()
    pipeline.begin(recorder, transcribe: false, at: 0)
    _ = pipeline.feed([Float](repeating: 0.2, count: 16_000), from: .me, at: 1)
    _ = pipeline.pause(at: 1)
    pipeline.interrupted()
    pipeline.end(at: 60)
    recorder.close()
    #expect(try samples(in: recorder.folder.appendingPathComponent("Me.caf")) == 16_000)
}

// MARK: Markers

@Test func markersAreSavedWithTheSessionAndReadBackByTheLibrary() throws {
    let root = scratchRoot()
    defer { try? FileManager.default.trashItem(at: root, resultingItemURL: nil) }
    let recorder = try SessionRecorder(root: root, speakers: [.me])
    recorder.saveMarkers([3.2, 761.9])
    recorder.close()
    let text = try String(contentsOf: recorder.folder.appendingPathComponent(SessionRecorder.markersName), encoding: .utf8)
    #expect(text == "00:00:03\n00:12:41\n")
    #expect(SessionLibrary.summary(of: recorder.folder)?.markers == [3, 761])
    #expect(RecordingClock.parse("01:02:05") == 3_725)
    #expect(RecordingClock.parse("nonsense") == nil && RecordingClock.parse("") == nil)
}

@Test func markersSitInTheTranscriptBetweenTheLinesAroundThem() {
    let started = DateComponents(calendar: .current, year: 2026, month: 12, day: 15, hour: 9, minute: 30).date!
    let lines = [TranscriptLine(speaker: .me, at: 2, text: "Hello", latencyMs: 0, isFinal: true),
                 TranscriptLine(speaker: .guest, at: 70, text: "Hi there", latencyMs: 0, isFinal: true)]
    let markdown = LiveTranscript.markdown(lines: lines, markers: [30, 90], started: started)
    #expect(markdown.split(separator: "\n").map(String.init) == [
        "# LightPod session, 15 December 2026, 09:30",
        "**[00:02] Me:** Hello",
        "**[00:30] Marker 1**",
        "**[01:10] Guest:** Hi there",
        "**[01:30] Marker 2**",
    ])
}

// MARK: Clip warning

@Test func theClipWarningShowsWhenTooLoudAndHoldsAFewSeconds() {
    var warning = ClipWarning()
    let shown = [warning.update(peakDB: -6, clips: 0, dt: 0.08),
                 warning.update(peakDB: -0.5, clips: 0, dt: 0.08),
                 warning.update(peakDB: -30, clips: 0, dt: 3),
                 warning.update(peakDB: -30, clips: 0, dt: 1.5),
                 warning.update(peakDB: -30, clips: 1, dt: 0.08),
                 warning.update(peakDB: -30, clips: 1, dt: 5),
                 warning.update(peakDB: -30, clips: 0, dt: 0.08)]
    // Hot is not a clip; near full scale is; held so it can be read, then gone; a Studio clip counts too; the
    // counter resetting for a new recording is not a clip.
    #expect(shown == [false, true, true, false, true, false, false])
}
