import Foundation
import ScreenCaptureKit

/// Just me records the microphone only and never touches ScreenCaptureKit; Interview adds the guest from the Mac's
/// own audio output. Remembered between launches.
public enum RecordingMode: String, CaseIterable, Sendable {
    case justMe
    case interview

    static let defaultsKey = "recordingMode"

    public var title: String { self == .justMe ? "Just me" : "Interview" }
    public var capturesGuest: Bool { self == .interview }
    public var speakers: [Speaker] { capturesGuest ? [.me, .guest] : [.me] }

    public static func load(from defaults: UserDefaults = .standard) -> RecordingMode {
        defaults.string(forKey: defaultsKey).flatMap(RecordingMode.init(rawValue:)) ?? .justMe
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

/// The one big button's state: ready -> starting -> recording -> stopping -> saved (which records again on a press).
public enum RecorderPhase: Equatable, Sendable {
    case ready, starting, recording, stopping, saved

    public enum Event: Sendable { case pressed, started, failed, stopped, discarded }
    public enum Action: Sendable { case start, stop }

    public func after(_ event: Event) -> RecorderPhase {
        switch (self, event) {
        case (.ready, .pressed), (.saved, .pressed): .starting
        case (.starting, .started): .recording
        case (.starting, .failed): .ready
        case (.recording, .pressed): .stopping
        case (.stopping, .stopped): .saved
        case (.stopping, .discarded): .ready
        default: self
        }
    }

    /// What the button, or the Space bar, does now; nil while a start or stop is still under way.
    public var action: Action? {
        switch self {
        case .ready, .saved: .start
        case .recording: .stop
        case .starting, .stopping: nil
        }
    }

    public var isRecording: Bool { self == .recording || self == .stopping }
    public var canChangeMode: Bool { action == .start }
}

/// The menu bar item: a podcast mic, filled in a circle while audio is being written, an empty circle while paused
/// (menu bar icons are template images, so the shape carries the state, not a colour).
public enum MenuBarStatus: Equatable, Sendable {
    case ready, starting, recording, paused, stopping, saved

    public init(phase: RecorderPhase, paused: Bool) {
        switch phase {
        case .ready: self = .ready
        case .starting: self = .starting
        case .recording: self = paused ? .paused : .recording
        case .stopping: self = .stopping
        case .saved: self = .saved
        }
    }

    public var symbol: String {
        switch self {
        case .recording, .stopping: "music.mic.circle.fill"
        case .paused: "music.mic.circle"
        case .ready, .starting, .saved: "music.mic"
        }
    }

    public var title: String {
        switch self {
        case .ready: "Ready"
        case .starting: "Starting…"
        case .recording: "Recording"
        case .paused: "Paused"
        case .stopping: "Saving…"
        case .saved: "Saved"
        }
    }

    public var showsClock: Bool { self == .recording || self == .paused }
}

/// How bright the menu bar panel's ring is, 0 to 1: dim when idle or paused, and while recording it follows the live
/// level (steady instead with Reduce Motion). The ring's glow radius, blur and swell all scale with it, as the main
/// window's mic glow does with `GlowMeter`.
public enum PodRingGlow {
    public static let idle = 0.3
    public static let paused = 0.25
    public static let busy = 0.5
    public static let steady = 0.85
    /// Recording but silent: just above idle, so the whole range above it is left for the voice.
    public static let recordingFloor = 0.35
    /// The level (RMS, -60 to 0 dBFS as 0 to 1) is stretched so speech, about -36 to -9 dBFS, spans the full range.
    public static let speechFrom: Float = 0.4
    public static let speechTo: Float = 0.85

    public static func target(_ status: MenuBarStatus, level: Float, reduceMotion: Bool) -> Double {
        switch status {
        case .recording:
            reduceMotion ? steady : recordingFloor + (1 - recordingFloor) * Double(max(0, min(1, (level - speechFrom) / (speechTo - speechFrom))))
        case .paused: paused
        case .starting, .stopping: busy
        case .ready, .saved: idle
        }
    }

    /// One step per level reading: quick to rise, slower to fall, so the ring swells with speech instead of flickering.
    public static func smoothed(_ current: Double, toward target: Double) -> Double {
        current + (target - current) * (target > current ? 0.75 : 0.15)
    }

    /// The scanline flicker while recording: a brief blink every few seconds, never a steady strobe.
    public static func flickers(at time: TimeInterval) -> Bool {
        time.truncatingRemainder(dividingBy: 3.4) < 0.12
    }
}

/// What went wrong, in plain words, with the System Settings pane that fixes it.
public enum Problem: Equatable, Sendable {
    case microphoneRefused
    case guestAudioRefused
    case microphoneDidNotStart(String)
    case couldNotStart(String)

    public var title: String {
        switch self {
        case .microphoneRefused: "LightPod can't hear your microphone"
        case .guestAudioRefused: "LightPod can't hear your guest"
        case .microphoneDidNotStart: "The microphone didn't start"
        case .couldNotStart: "Recording didn't start"
        }
    }

    public var message: String {
        switch self {
        case .microphoneRefused:
            "macOS has the microphone switched off for LightPod. Turn LightPod on under Privacy & Security, Microphone."
        case .guestAudioRefused:
            "The guest comes from your Mac's sound, which macOS files under Screen Recording, and LightPod isn't allowed it yet. "
                + "LightPod only listens to the sound, it never records your screen. After allowing it, quit and reopen LightPod."
        case let .microphoneDidNotStart(detail):
            "\(detail). Check it is plugged in, or pick another microphone from the menu at the top right."
        case let .couldNotStart(detail): detail
        }
    }

    public var settingsURL: URL? {
        switch self {
        case .microphoneRefused: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        case .guestAudioRefused: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        case .microphoneDidNotStart, .couldNotStart: nil
        }
    }

    /// ScreenCaptureKit reports a refused Screen Recording permission as "The user declined TCCs for application,
    /// window, display capture" (SCStreamError.userDeclined).
    public static func guestAudio(_ error: Error) -> Problem {
        let error = error as NSError
        if error.domain == SCStreamErrorDomain, error.code == SCStreamError.Code.userDeclined.rawValue { return .guestAudioRefused }
        if error.localizedDescription.localizedCaseInsensitiveContains("declined") { return .guestAudioRefused }
        return .couldNotStart("The Mac's sound couldn't be opened: \(error.localizedDescription)")
    }
}

/// The first-run set-up card: one tick per thing LightPod needs.
public struct SetupItem: Equatable, Sendable, Identifiable {
    public enum Kind: Sendable { case microphone, screenRecording, focus }

    public let kind: Kind
    public let title: String
    public let done: Bool
    public var id: String { title }

    /// Screen Recording only counts in Interview, which is the only mode that uses it.
    public static func checklist(microphone: Bool, screenRecording: Bool, mode: RecordingMode, focus: FocusStatus) -> [SetupItem] {
        var items = [SetupItem(kind: .microphone, title: "Microphone allowed", done: microphone)]
        if mode.capturesGuest {
            items.append(SetupItem(kind: .screenRecording, title: "Screen Recording allowed (for your guest's sound)", done: screenRecording))
        }
        items.append(SetupItem(kind: .focus, title: "Do Not Disturb shortcuts added", done: focus != .notSetUp && focus != .checking))
        return items
    }
}

public enum RecordingClock {
    /// 00:12:41
    public static func format(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds))
        return String(format: "%02d:%02d:%02d", whole / 3_600, whole / 60 % 60, whole % 60)
    }

    /// "00:12:41" back to seconds; nil for anything else.
    public static func parse(_ text: String) -> TimeInterval? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":").map { Int($0) }
        guard parts.count == 3, let h = parts[0], let m = parts[1], let s = parts[2] else { return nil }
        return TimeInterval(h * 3_600 + m * 60 + s)
    }
}

/// The glow behind the mic is the level indicator: dim blue when quiet, blue when healthy (-24 to -9 dBFS peaks),
/// blending into red as it gets hot (-9 to -3), red above -3 (held briefly so a single peak is seen). Fast attack,
/// slow release, so it does not flicker. No green.
public struct GlowMeter: Sendable {
    public enum Zone: Sendable { case quiet, healthy, hot, loud }

    public struct RGB: Equatable, Sendable {
        public let red, green, blue: Double
    }

    public struct Glow: Equatable, Sendable {
        public let zone: Zone
        public let colour: RGB
        /// 0...1
        public let intensity: Double
    }

    public static let healthyFloor: Float = -24
    public static let hotFrom: Float = -9
    public static let loudFrom: Float = -3
    public static let redHold: TimeInterval = 0.6
    public static let releasePerSecond: Float = 18

    /// GLITCH RGB: 3D7BFF, F0455A.
    public static let blueColour = RGB(red: 0x3D / 255, green: 0x7B / 255, blue: 1)
    public static let redColour = RGB(red: 0xF0 / 255, green: 0x45 / 255, blue: 0x5A / 255)

    public private(set) var smoothedDB: Float = -100
    private var holdLeft: TimeInterval = 0

    public init() {}

    public static func zone(_ dB: Float) -> Zone {
        dB > loudFrom ? .loud : dB > hotFrom ? .hot : dB >= healthyFloor ? .healthy : .quiet
    }

    /// Feeds the loudest peak since the last call (dBFS) and the seconds since then.
    public mutating func update(peakDB: Float, dt: TimeInterval) -> Glow {
        smoothedDB = peakDB >= smoothedDB ? peakDB : max(peakDB, smoothedDB - Self.releasePerSecond * Float(dt))
        holdLeft = peakDB > Self.loudFrom ? Self.redHold : max(0, holdLeft - dt)
        return holdLeft > 0 ? Self.glow(Self.loudFrom + 0.1) : Self.glow(smoothedDB)
    }

    public static func glow(_ dB: Float) -> Glow {
        let zone = zone(dB)
        switch zone {
        case .quiet:
            return Glow(zone: zone, colour: blueColour, intensity: 0.06 + 0.12 * fraction(dB, from: -60, to: healthyFloor))
        case .healthy:
            return Glow(zone: zone, colour: blueColour, intensity: 0.4 + 0.35 * fraction(dB, from: healthyFloor, to: hotFrom))
        case .hot:
            let t = fraction(dB, from: hotFrom, to: loudFrom)
            let colour = RGB(red: mix(blueColour.red, redColour.red, t), green: mix(blueColour.green, redColour.green, t),
                             blue: mix(blueColour.blue, redColour.blue, t))
            return Glow(zone: zone, colour: colour, intensity: 0.75 + 0.15 * t)
        case .loud:
            return Glow(zone: zone, colour: redColour, intensity: 1)
        }
    }

    /// Linear peak (0...1) to dBFS, floored at -100.
    public static func dBFS(_ peak: Float) -> Float { 20 * log10(max(peak, 1e-5)) }

    private static func fraction(_ value: Float, from low: Float, to high: Float) -> Double {
        Double(max(0, min(1, (value - low) / (high - low))))
    }

    private static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
}
