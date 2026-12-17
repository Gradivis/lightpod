import AVFoundation
import Foundation

public struct SavedFile: Equatable, Sendable {
    public let name: String
    public let bytes: Int64
}

/// One recorded session folder, read back from disk: what is really there, not what was meant to be.
public struct SessionSummary: Identifiable, Equatable, Sendable {
    public let folder: URL
    public let started: Date
    /// The longest 16 kHz track, so it is what the audio actually holds.
    public let duration: TimeInterval
    public let files: [SavedFile]
    /// Seconds into the session, from `markers.txt`.
    public let markers: [TimeInterval]

    public var id: String { folder.lastPathComponent }
    public var hasGuest: Bool { files.contains { $0.name == "Guest.caf" } }
    public var title: String { hasGuest ? "Me and Guest" : "Just me" }
    public var transcript: URL? {
        files.contains { $0.name == "transcript.md" } ? folder.appendingPathComponent("transcript.md") : nil
    }

    /// "15 Dec 2026, 09:30"
    public var dateText: String {
        let format = DateFormatter()
        format.dateFormat = "d MMM yyyy, HH:mm"
        return format.string(from: started)
    }

    /// What the folder holds, in plain words.
    public var contents: String {
        let audio = files.filter { $0.name.hasSuffix(".caf") }.count
        let tracks = hasGuest ? "Two audio tracks (you and the guest)" : audio > 1 ? "Your mic, plus the HQ master" : "Your mic"
        return tracks + (transcript == nil ? "" : " and the transcript") + ", in one folder."
    }
}

/// The Library sidebar: every session folder under `root`, newest first.
@MainActor
public final class SessionLibrary: ObservableObject {
    @Published public private(set) var sessions: [SessionSummary] = []
    public let root: URL

    public init(root: URL = SessionRecorder.sessionsRoot) {
        self.root = root
    }

    public func reload() async {
        let root = root
        sessions = await Task.detached { Self.scan(root) }.value
    }

    /// Moves the session's folder to the Trash (never removes it), then drops it from the list.
    public func moveToTrash(_ session: SessionSummary,
                            using trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        try trash(session.folder)
        sessions.removeAll { $0.id == session.id }
    }

    public nonisolated static func scan(_ root: URL) -> [SessionSummary] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.compactMap { summary(of: root.appendingPathComponent($0)) }.sorted { $0.started > $1.started }
    }

    /// Nil when `folder` is not a folder.
    public nonisolated static func summary(of folder: URL) -> SessionSummary? {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { return nil }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        let files = urls.compactMap { url -> SavedFile? in
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
            return SavedFile(name: url.lastPathComponent, bytes: Int64(values.fileSize ?? 0))
        }.sorted { $0.name < $1.name }
        // Dinidh.caf: the mic track's name in sessions recorded before it became Me.caf.
        let duration = ["Me.caf", "Guest.caf", "Dinidh.caf"].compactMap { name -> TimeInterval? in
            guard let file = try? AVAudioFile(forReading: folder.appendingPathComponent(name)) else { return nil }
            return Double(file.length) / file.fileFormat.sampleRate
        }.max() ?? 0
        let markers = (try? String(contentsOf: folder.appendingPathComponent(SessionRecorder.markersName), encoding: .utf8))
            .map { $0.split(separator: "\n").compactMap { RecordingClock.parse(String($0)) } } ?? []
        return SessionSummary(folder: folder, started: started(folder), duration: duration, files: files, markers: markers)
    }

    public nonisolated static func transcriptText(of session: SessionSummary) -> String? {
        session.transcript.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    /// From the folder's name (`yyyy-MM-dd HHmmss`), or when it was made if someone renamed it.
    private nonisolated static func started(_ folder: URL) -> Date {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HHmmss"
        if let date = stamp.date(from: folder.lastPathComponent) { return date }
        return (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
    }
}
