import AVFoundation
import Foundation

/// Saves one session: each stream's raw audio as it arrives (`Guest.caf`, `Me.caf`, 16 kHz mono) and the
/// transcript beside them, under `~/Library/Application Support/LightPod/Sessions/<yyyy-MM-dd HHmmss>/`.
/// At High and Studio quality it also keeps the master, `Me-HQ.caf`: the mic as the hardware delivers it, at its
/// own rate, bit depth and channels, unprocessed. If the mic changes mid-session the master continues in a new part
/// (`Me-HQ part 2 (from 12-41).caf`), never resampled.
/// CAF is written as it goes and stays readable without a clean close, so a crash loses seconds, not the session.
public final class SessionRecorder: @unchecked Sendable {
    public let folder: URL
    private let queue = DispatchQueue(label: "lightpod.recorder")
    private var files: [Speaker: AVAudioFile] = [:]
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private var masterWish: StreamFormat?
    /// A shape whose file could not be opened is not retried on every buffer.
    private var failedShape: AVAudioFormat?
    private let keepsMaster: Bool
    private var master: AVAudioFile?
    private var masterParts = 0

    public static let sessionsRoot = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LightPod/Sessions")

    /// Just me passes only `.me`, so no empty Guest.caf. `master` keeps the HQ file; `masterWish` is the device's
    /// own format (its bit depth is used; rate and channels always come from what actually arrives).
    public init(root: URL = SessionRecorder.sessionsRoot, speakers: [Speaker] = [.guest, .me], master: Bool = false,
                masterWish: StreamFormat? = nil) throws {
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HHmmss"
        folder = root.appendingPathComponent(stamp.string(from: Date()))
        keepsMaster = master
        self.masterWish = masterWish
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
        for speaker in speakers {
            files[speaker] = try AVAudioFile(forWriting: folder.appendingPathComponent("\(speaker.rawValue).caf"), settings: settings,
                                             commonFormat: .pcmFormatFloat32, interleaved: false)
        }
    }

    /// `silenceBefore` frames of digital silence go in first (a gap while the mic was switched or missing).
    public func write(_ samples: [Float], from speaker: Speaker, silenceBefore: Int = 0) {
        queue.async { [self] in
            guard let file = files[speaker] else { return }
            writeSilence(silenceBefore, to: file)
            guard !samples.isEmpty,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
            buffer.frameLength = buffer.frameCapacity
            samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            try? file.write(from: buffer)
        }
    }

    /// The master: `buffer` must be the recorder's own copy (the tap reuses its buffers). A buffer in a different
    /// rate or channel count than the current part starts the next part at `elapsed`.
    public func writeMaster(_ buffer: AVAudioPCMBuffer, silenceBefore: Int, elapsed: TimeInterval) {
        guard keepsMaster else { return }
        queue.async { [self] in
            if master.map({ !Self.sameShape($0.processingFormat, buffer.format) }) ?? true {
                if let failedShape, Self.sameShape(failedShape, buffer.format) { return }
                master = openMasterPart(for: buffer.format, at: elapsed)
                failedShape = master == nil ? buffer.format : nil
            }
            guard let master else { return }
            writeSilence(silenceBefore, to: master)
            try? master.write(from: buffer)
        }
    }

    /// The device now delivering (after a mic change), so its part gets that device's own bit depth.
    public func setMasterWish(_ wish: StreamFormat?) {
        queue.async { [self] in masterWish = wish }
    }

    /// Silence to the end of the session on the current master part.
    public func padMaster(_ frames: Int) {
        queue.async { [self] in
            if let master { writeSilence(frames, to: master) }
        }
    }

    public func saveTranscript(_ markdown: String) {
        queue.async { [folder] in
            try? markdown.write(to: folder.appendingPathComponent("transcript.md"), atomically: true, encoding: .utf8)
        }
    }

    public static let markersName = "markers.txt"

    /// One `hh:mm:ss` per line, rewritten whole on every new marker.
    public func saveMarkers(_ markers: [TimeInterval]) {
        let text = markers.map { RecordingClock.format($0) + "\n" }.joined()
        queue.async { [folder] in
            try? text.write(to: folder.appendingPathComponent(Self.markersName), atomically: true, encoding: .utf8)
        }
    }

    /// Closes every audio file; waits for queued writes first.
    public func close() {
        queue.sync { files = [:]; master = nil }
    }

    /// A recording with less audio than this is not kept.
    public static let minimumKeptDuration: TimeInterval = 10

    /// Moves a closed session to the Trash when its audio (pauses left out, as the Saved screen shows it) is under
    /// `minimumKeptDuration`. True when it was moved; a session the Trash refused is kept.
    public static func discardIfTooShort(_ folder: URL, trash: (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }) -> Bool {
        guard (SessionLibrary.summary(of: folder)?.duration ?? 0) < minimumKeptDuration else { return false }
        return (try? trash(folder)) != nil
    }

    /// What the master file holds when `arriving` is what the mic delivers: its rate and channels, and the device's
    /// own bit depth (32-bit float when the device did not say), so the file never claims more than the hardware.
    public static func masterFileFormat(arriving: AVAudioFormat, wish: StreamFormat?) -> StreamFormat {
        let depth = wish.map { $0.isFloat ? 32 : $0.bitDepth <= 16 ? 16 : $0.bitDepth <= 24 ? 24 : 32 } ?? 32
        return StreamFormat(sampleRate: arriving.sampleRate, bitDepth: depth, isFloat: wish?.isFloat ?? true,
                            channels: Int(arriving.channelCount))
    }

    public static func masterName(part: Int, elapsed: TimeInterval) -> String {
        guard part > 1 else { return "Me-HQ.caf" }
        let whole = Int(elapsed)
        let from = whole >= 3_600 ? String(format: "%d-%02d-%02d", whole / 3_600, whole / 60 % 60, whole % 60)
            : String(format: "%02d-%02d", whole / 60, whole % 60)
        return "Me-HQ part \(part) (from \(from)).caf"
    }

    /// A copy the recorder can keep, zeroed when `silent` (muted).
    public static func copy(_ buffer: AVAudioPCMBuffer, silent: Bool) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        copy.frameLength = buffer.frameLength
        let from = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (source, target) in zip(from, to) {
            guard let destination = target.mData else { continue }
            let bytes = Int(min(source.mDataByteSize, target.mDataByteSize))
            if silent || source.mData == nil {
                memset(destination, 0, bytes)
            } else {
                memcpy(destination, source.mData!, bytes)
            }
        }
        return copy
    }

    private func openMasterPart(for arriving: AVAudioFormat, at elapsed: TimeInterval) -> AVAudioFile? {
        let shape = Self.masterFileFormat(arriving: arriving, wish: masterWish)
        let url = folder.appendingPathComponent(Self.masterName(part: masterParts + 1, elapsed: elapsed))
        var settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: shape.sampleRate,
                                       AVNumberOfChannelsKey: shape.channels, AVLinearPCMBitDepthKey: shape.bitDepth,
                                       AVLinearPCMIsFloatKey: shape.isFloat, AVLinearPCMIsNonInterleaved: false]
        // More than two channels need a layout or the file won't open; keep them as numbered discrete channels.
        if shape.channels > 2,
           let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | AudioChannelLayoutTag(shape.channels)) {
            settings[AVChannelLayoutKey] = Data(bytes: layout.layout, count: MemoryLayout<AudioChannelLayout>.size)
        }
        guard let file = try? AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
                                          interleaved: arriving.isInterleaved) else { return nil }
        masterParts += 1
        return file
    }

    private func writeSilence(_ frames: Int, to file: AVAudioFile) {
        var left = frames
        let chunk = Int(file.processingFormat.sampleRate)
        while left > 0 {
            let count = min(left, chunk)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count)) else { return }
            buffer.frameLength = AVAudioFrameCount(count)
            for audio in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
                if let data = audio.mData { memset(data, 0, Int(audio.mDataByteSize)) }
            }
            try? file.write(from: buffer)
            left -= count
        }
    }

    static func sameShape(_ a: AVAudioFormat, _ b: AVAudioFormat) -> Bool {
        a.sampleRate == b.sampleRate && a.channelCount == b.channelCount && a.isInterleaved == b.isInterleaved
    }
}
