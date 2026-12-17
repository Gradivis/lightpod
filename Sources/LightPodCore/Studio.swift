import Foundation

/// The HQ control's three notches. Standard is P1: 16 kHz mono for the transcriber. High and Studio also keep the
/// mic as it arrives from the hardware, untouched, in `Me-HQ.caf`. Studio picks the device's best format,
/// warns before a start with no signal, and counts clips. Just me only.
public enum HQLevel: Int, CaseIterable, Sendable {
    case standard, high, studio

    static let defaultsKey = "hqLevel"

    public var title: String {
        switch self {
        case .standard: "Standard"
        case .high: "High"
        case .studio: "Studio"
        }
    }

    public var keepsMaster: Bool { self != .standard }

    /// The menu-bar QUALITY pill: Standard, High, Studio, then round again.
    public var next: HQLevel { HQLevel(rawValue: (rawValue + 1) % Self.allCases.count)! }

    public static func load(from defaults: UserDefaults = .standard) -> HQLevel {
        HQLevel(rawValue: defaults.integer(forKey: defaultsKey)) ?? .standard
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }

    /// The format the master file is recorded in, chosen from what the hardware really offers; nil for Standard, or
    /// when the device reports nothing (the file then says what macOS delivered).
    /// High: the best rate up to 48 kHz. Studio: the best rate the device has. Both: the deepest bit depth at that
    /// rate, never more than two channels.
    public func masterFormat(from available: [StreamFormat]) -> StreamFormat? {
        guard keepsMaster, !available.isEmpty else { return nil }
        let rates = Set(available.map(\.sampleRate)).sorted()
        let rate: Double
        switch self {
        case .standard: return nil
        case .high: rate = rates.last { $0 <= 48_000 } ?? rates[0]
        case .studio: rate = rates.last!
        }
        let atRate = available.filter { $0.sampleRate == rate }
        let channels = atRate.map(\.channels).filter { $0 <= 2 }.max() ?? atRate.map(\.channels).min()!
        return atRate.filter { $0.channels == channels }.max { $0.bitDepth < $1.bitDepth }
    }
}

/// HQ is Just me only: choosing one moves the other and says so.
public enum CaptureSettings {
    public static func choosing(_ hq: HQLevel, in mode: RecordingMode) -> (mode: RecordingMode, notice: String?) {
        guard hq.keepsMaster, mode == .interview else { return (mode, nil) }
        return (.justMe, "\(hq.title) quality records your mic only, so LightPod switched to Just me.")
    }

    public static func choosing(_ mode: RecordingMode, with hq: HQLevel) -> (hq: HQLevel, notice: String?) {
        guard hq.keepsMaster, mode == .interview else { return (hq, nil) }
        return (.standard, "Interview records at Standard quality, so HQ is back on Standard.")
    }
}

/// Keeps a track on the session clock: after the mic is interrupted (switched, unplugged, its format changed) the gap
/// is filled with silence before the next buffer, so every file still lines up with the others and the transcript.
/// Only after an interruption: between them the device's own clock is trusted, so slow drift against the Mac's clock
/// never puts a sliver of silence into the middle of a take.
public struct AlignedTrack: Sendable {
    public let rate: Double
    /// Seconds into the session where this track begins.
    public let origin: TimeInterval
    public private(set) var written = 0
    private var interrupted = false
    /// Smaller gaps are ordinary buffer jitter.
    public static let tolerance: TimeInterval = 0.25

    public init(rate: Double, origin: TimeInterval = 0) {
        self.rate = rate
        self.origin = origin
    }

    /// The mic stopped delivering for a while; the next buffer is checked against the clock.
    public mutating func interrupt() { interrupted = true }

    /// Silence (frames) to write before `frames` that arrived `elapsed` seconds into the session.
    public mutating func silenceBefore(frames: Int, at elapsed: TimeInterval) -> Int {
        defer { written += frames }
        guard interrupted else { return 0 }
        interrupted = false
        let gap = Int(((elapsed - origin) * rate).rounded()) - frames - written
        let pad = Double(gap) > Self.tolerance * rate ? gap : 0
        written += pad
        return pad
    }

    /// Silence to close the track at the end of the session, if the mic was lost before the stop.
    public mutating func silenceToEnd(at elapsed: TimeInterval) -> Int {
        silenceBefore(frames: 0, at: elapsed)
    }
}

/// Counts clips: a sample at full scale is one, and anything within half a second of it belongs to the same clip.
public struct ClipCounter: Sendable {
    public private(set) var count = 0
    private var sinceLast = Int.max / 2
    public static let threshold: Float = 0.999

    public init() {}

    public mutating func feed(_ samples: UnsafeBufferPointer<Float>, rate: Double) {
        let window = Int(rate / 2)
        for sample in samples {
            if abs(sample) >= Self.threshold {
                if sinceLast >= window { count += 1 }
                sinceLast = 0
            } else {
                sinceLast += 1
            }
        }
    }

    public mutating func feed(_ samples: [Float], rate: Double) {
        samples.withUnsafeBufferPointer { feed($0, rate: rate) }
    }
}

/// "Too loud" in plain words: a mic peak within 1 dB of full scale (any mode), or a new clip on the Studio master,
/// held for a few seconds so it can be read.
public struct ClipWarning: Sendable {
    public static let threshold: Float = -1
    public static let hold: TimeInterval = 4
    private var left: TimeInterval = 0
    private var clipsSeen = 0

    public init() {}

    public mutating func update(peakDB: Float, clips: Int, dt: TimeInterval) -> Bool {
        left = peakDB >= Self.threshold || clips > clipsSeen ? Self.hold : max(0, left - dt)
        clipsSeen = clips
        return left > 0
    }
}

public enum StudioCheck {
    /// A peak above this (dBFS) counts as the mic hearing something.
    public static let signalFloor: Float = -50
    public static let window: TimeInterval = 20

    /// Studio warns before starting when the mic has heard nothing lately (muted, the wrong input, a dead cable).
    public static func needsWarning(lastSignal: Date?, now: Date = Date()) -> Bool {
        guard let lastSignal else { return true }
        return now.timeIntervalSince(lastSignal) > window
    }
}

/// What the mic set-up guide says about the level right now: aim for peaks of -12 to -6 dBFS on ordinary speech.
public enum LevelAdvice {
    public static func words(peakDB: Float) -> String {
        switch peakDB {
        case ..<(-40): "Silent. Speak normally, or check the mic isn't muted"
        case ..<(-24): "Too quiet: turn the gain up"
        case ..<(-12): "A little quiet: a touch more gain"
        case ..<(-6): "Just right"
        case ..<(-3): "Hot: fine on loud words only"
        default: "Too loud: turn the gain down"
        }
    }
}
