import Foundation

/// What one audio stream really carries, read from the hardware: never more than the device sends.
public struct StreamFormat: Hashable, Sendable {
    public let sampleRate: Double
    public let bitDepth: Int
    public let isFloat: Bool
    public let channels: Int

    public init(sampleRate: Double, bitDepth: Int, isFloat: Bool, channels: Int) {
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.isFloat = isFloat
        self.channels = channels
    }

    /// "48 kHz, 16-bit, stereo"
    public var plainWords: String {
        let rate = sampleRate.truncatingRemainder(dividingBy: 1_000) == 0
            ? "\(Int(sampleRate / 1_000)) kHz" : String(format: "%.1f kHz", sampleRate / 1_000)
        let depth = isFloat ? "\(bitDepth)-bit float" : "\(bitDepth)-bit"
        let layout = channels == 1 ? "mono" : channels == 2 ? "stereo" : "\(channels) channels"
        return "\(rate), \(depth), \(layout)"
    }
}

public struct AudioDevice: Equatable, Sendable, Identifiable {
    public let id: UInt32
    public let uid: String
    public let name: String
    public let inputChannels: Int
    public let outputChannels: Int
    public let isHeadphones: Bool

    public init(id: UInt32, uid: String, name: String, inputChannels: Int, outputChannels: Int, isHeadphones: Bool = false) {
        self.id = id
        self.uid = uid
        self.name = name
        self.inputChannels = inputChannels
        self.outputChannels = outputChannels
        self.isHeadphones = isHeadphones
    }

    public var hasInput: Bool { inputChannels > 0 }
    public var hasOutput: Bool { outputChannels > 0 }
}

public enum AudioDirection: Sendable { case input, output }

/// The slice of CoreAudio LightPod uses, behind a protocol so the selection logic is tested with a fake.
public protocol AudioHardware: AnyObject, Sendable {
    func devices() -> [AudioDevice]
    func defaultDeviceUID(_ direction: AudioDirection) -> String?
    @discardableResult func setDefaultDevice(uid: String, _ direction: AudioDirection) -> Bool
    /// 0...1, or nil when the device has no software volume (the level is set on the device itself).
    func volume(uid: String, _ direction: AudioDirection) -> Float?
    func setVolume(_ value: Float, uid: String, _ direction: AudioDirection)
    /// The input formats the hardware itself offers.
    func inputFormats(uid: String) -> [StreamFormat]
    func nominalSampleRate(uid: String) -> Double?
    @discardableResult func setNominalSampleRate(_ rate: Double, uid: String) -> Bool
    /// Called (on any thread) when devices come or go or a system default changes.
    func observeChanges(_ onChange: @escaping @Sendable () -> Void)
}

/// The input LightPod uses: "System default" follows whatever is chosen in System Settings, a named device sticks.
public enum InputChoice: Equatable, Sendable {
    case systemDefault
    case device(uid: String, name: String)

    static let uidKey = "inputDeviceUID"
    static let nameKey = "inputDeviceName"

    public static func load(from defaults: UserDefaults = .standard) -> InputChoice {
        guard let uid = defaults.string(forKey: uidKey), !uid.isEmpty else { return .systemDefault }
        return .device(uid: uid, name: defaults.string(forKey: nameKey) ?? uid)
    }

    public func save(to defaults: UserDefaults = .standard) {
        switch self {
        case .systemDefault:
            defaults.removeObject(forKey: Self.uidKey)
            defaults.removeObject(forKey: Self.nameKey)
        case let .device(uid, name):
            defaults.set(uid, forKey: Self.uidKey)
            defaults.set(name, forKey: Self.nameKey)
        }
    }
}

public struct InputResolution: Equatable, Sendable {
    public let device: AudioDevice?
    /// Plain words when LightPod is not using what was chosen.
    public let notice: String?
}

public enum InputSelection {
    /// A chosen device that has gone falls back to the system default and is picked up again when it returns,
    /// because the choice itself is kept.
    public static func resolve(_ choice: InputChoice, devices: [AudioDevice], systemDefaultUID: String?) -> InputResolution {
        let inputs = devices.filter(\.hasInput)
        let fallback = inputs.first { $0.uid == systemDefaultUID } ?? inputs.first
        switch choice {
        case .systemDefault:
            return InputResolution(device: fallback, notice: fallback == nil ? noMicrophone : nil)
        case let .device(uid, name):
            if let chosen = inputs.first(where: { $0.uid == uid }) { return InputResolution(device: chosen, notice: nil) }
            guard let fallback else { return InputResolution(device: nil, notice: noMicrophone) }
            return InputResolution(device: fallback,
                                   notice: "\(name) isn't connected, so LightPod is using \(fallback.name). It switches back when \(name) returns.")
        }
    }

    public static let noMicrophone = "No microphone is connected. Anything already recording is kept, with silence until a mic is back."
}
