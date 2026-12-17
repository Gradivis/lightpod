import AVFoundation
import Foundation
@testable import LightPodCore
import Testing

/// A stand-in Trash: moves the folder aside (never removes it) and remembers what it moved.
private final class FakeTrash {
    let bin = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lightpod-trash-\(UUID().uuidString)")
    var moved: [URL] = []

    func callAsFunction(_ url: URL) throws {
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(url.lastPathComponent))
        moved.append(url)
    }
}

private func scratchRoot() -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lightpod-test-\(UUID().uuidString)")
}

/// A closed session holding `seconds` of 16 kHz mic audio.
private func session(seconds: Double, in root: URL) throws -> URL {
    let recorder = try SessionRecorder(root: root, speakers: [.me])
    recorder.write([Float](repeating: 0.1, count: Int((seconds * 16_000).rounded())), from: .me)
    recorder.saveTranscript("# LightPod session")
    recorder.close()
    return recorder.folder
}

@Test func aRecordingUnderTenSecondsGoesToTheTrashAndLeavesTheLibrary() throws {
    let root = scratchRoot()
    let trash = FakeTrash()
    defer { [root, trash.bin].forEach { try? FileManager.default.trashItem(at: $0, resultingItemURL: nil) } }
    let folder = try session(seconds: 9.9, in: root)

    #expect(SessionRecorder.discardIfTooShort(folder, trash: trash.callAsFunction))
    #expect(trash.moved == [folder], "moved to the Trash, not removed")
    #expect(FileManager.default.fileExists(atPath: trash.bin.appendingPathComponent(folder.lastPathComponent).path))
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    #expect(SessionLibrary.scan(root).isEmpty)
}

@Test func tenSecondsOrMoreIsKept() throws {
    let root = scratchRoot()
    let trash = FakeTrash()
    defer { try? FileManager.default.trashItem(at: root, resultingItemURL: nil) }
    let folder = try session(seconds: 10.0, in: root)

    #expect(SessionRecorder.minimumKeptDuration == 10)
    #expect(!SessionRecorder.discardIfTooShort(folder, trash: trash.callAsFunction))
    #expect(trash.moved.isEmpty)
    #expect(SessionLibrary.scan(root).map(\.folder.lastPathComponent) == [folder.lastPathComponent])
}

@Test func pausedTimeDoesNotCountTowardsTheTenSeconds() throws {
    let root = scratchRoot()
    let trash = FakeTrash()
    defer { [root, trash.bin].forEach { try? FileManager.default.trashItem(at: $0, resultingItemURL: nil) } }
    let recorder = try SessionRecorder(root: root, speakers: [.me])
    let pipeline = Pipeline()
    pipeline.begin(recorder, transcribe: false, at: 0)
    _ = pipeline.feed([Float](repeating: 0.1, count: 128_000), from: .me, at: 8)
    _ = pipeline.pause(at: 8)
    _ = pipeline.feed([Float](repeating: 0.1, count: 80_000), from: .me, at: 13)
    pipeline.resume(at: 20)
    _ = pipeline.feed([Float](repeating: 0.1, count: 30_400), from: .me, at: 21.9)
    pipeline.end(at: 21.9)
    recorder.close()

    #expect(abs((SessionLibrary.summary(of: recorder.folder)?.duration ?? 0) - 9.9) < 0.001,
            "21.9 s on the wall clock, 12 s of it paused: 9.9 s recorded")
    #expect(SessionRecorder.discardIfTooShort(recorder.folder, trash: trash.callAsFunction))
}

@Test func aDiscardedStopGoesBackToReady() {
    #expect(RecorderPhase.stopping.after(.discarded) == .ready)
    #expect(RecorderPhase.recording.after(.discarded) == .recording)
}
