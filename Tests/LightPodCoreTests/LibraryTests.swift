import AVFoundation
import Foundation
@testable import LightPodCore
import Testing

private func scratchRoot() -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lightpod-test-\(UUID().uuidString)")
}

/// A session as the recorder leaves it, renamed to `name` so two sessions made in the same second don't collide.
/// The recorder works in a staging folder beside `root`, so only the renamed sessions are in the library.
@discardableResult
private func makeSession(in root: URL, named name: String, speakers: [Speaker], seconds: Double, transcript: String? = nil) throws -> URL {
    let recorder = try SessionRecorder(root: root.appendingPathExtension("staging"), speakers: speakers)
    for speaker in speakers {
        recorder.write([Float](repeating: 0.1, count: Int(seconds * 16_000)), from: speaker)
    }
    if let transcript { recorder.saveTranscript(transcript) }
    recorder.close()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let target = root.appendingPathComponent(name)
    try FileManager.default.moveItem(at: recorder.folder, to: target)
    return target
}

private func discard(_ root: URL) {
    try? FileManager.default.trashItem(at: root, resultingItemURL: nil)
    try? FileManager.default.trashItem(at: root.appendingPathExtension("staging"), resultingItemURL: nil)
}

@Test func theLibraryListsSessionsNewestFirstWithWhatWasSaved() throws {
    let root = scratchRoot()
    defer { discard(root) }
    try makeSession(in: root, named: "2026-12-14 101500", speakers: [.me], seconds: 1)
    try makeSession(in: root, named: "2026-12-15 093000", speakers: [.me, .guest], seconds: 2, transcript: "# LightPod session\n")
    try "stray".write(to: root.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)

    let sessions = SessionLibrary.scan(root)
    #expect(sessions.map(\.folder.lastPathComponent) == ["2026-12-15 093000", "2026-12-14 101500"], "folders only, newest first")
    let interview = sessions[0]
    #expect(interview.hasGuest && interview.title == "Me and Guest")
    #expect(abs(interview.duration - 2) < 0.01, "the duration is what the audio file really holds")
    #expect(Set(interview.files.map(\.name)) == ["Me.caf", "Guest.caf", "transcript.md"])
    #expect(interview.files.allSatisfy { $0.bytes > 0 })
    #expect(SessionLibrary.transcriptText(of: interview) == "# LightPod session\n")
    #expect(interview.started == DateComponents(calendar: .current, year: 2026, month: 12, day: 15, hour: 9, minute: 30).date)
    let solo = sessions[1]
    #expect(!solo.hasGuest && solo.title == "Just me")
    #expect(solo.transcript == nil && SessionLibrary.transcriptText(of: solo) == nil, "no transcript, nothing to copy")
    #expect(abs(solo.duration - 1) < 0.01)
}

@Test func anOlderSessionWithTheFormerMicTrackNameStillReadsItsDuration() throws {
    let root = scratchRoot()
    defer { discard(root) }
    let folder = try makeSession(in: root, named: "2026-12-10 120000", speakers: [.me], seconds: 1.5)
    try FileManager.default.moveItem(at: folder.appendingPathComponent("Me.caf"), to: folder.appendingPathComponent("Dinidh.caf"))
    let session = try #require(SessionLibrary.scan(root).first)
    #expect(abs(session.duration - 1.5) < 0.01)
    #expect(session.title == "Just me")
}

@Test func aFolderWithAnUnexpectedNameIsStillListed() throws {
    let root = scratchRoot()
    defer { discard(root) }
    try makeSession(in: root, named: "renamed by hand", speakers: [.me], seconds: 0.5)
    #expect(SessionLibrary.scan(root).map(\.folder.lastPathComponent) == ["renamed by hand"], "raw audio is never hidden")
    #expect(SessionLibrary.scan(root.appendingPathComponent("missing")).isEmpty)
}

@Test @MainActor func deletingMovesTheFolderToTheTrashNeverRemovesIt() async throws {
    let root = scratchRoot()
    defer { discard(root) }
    let folder = try makeSession(in: root, named: "2026-12-15 093000", speakers: [.me], seconds: 0.5)
    try makeSession(in: root, named: "2026-12-15 100000", speakers: [.me], seconds: 0.5)
    let library = SessionLibrary(root: root)
    await library.reload()
    #expect(library.sessions.count == 2)
    var trashed: [URL] = []
    try library.moveToTrash(library.sessions.first { $0.folder.lastPathComponent == "2026-12-15 093000" }!) { trashed.append($0) }
    #expect(trashed.map(\.lastPathComponent) == [folder.lastPathComponent], "the one folder goes through the Trash")
    #expect(library.sessions.map(\.folder.lastPathComponent) == ["2026-12-15 100000"])
}
