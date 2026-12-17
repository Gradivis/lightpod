import AVFoundation
import Foundation
@testable import LightPodCore
import Testing

/// A microphone that behaves like the real AVAudioEngine input on macOS 27: the node reports a 2 ch 44.1 kHz
/// placeholder, and any tap not in the device's own rate and channel count is refused with -10868.
private final class FakeMic: MicrophoneInput, @unchecked Sendable {
    let hardwareFormat: AVAudioFormat
    let nodeFormat = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
    private(set) var tapped: AVAudioFormat?
    private(set) var started = false
    private(set) var refused = 0

    init(rate: Double, channels: AVAudioChannelCount, interleaved: Bool = false) {
        hardwareFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: interleaved)!
    }

    /// A device whose hardware side reads empty, as one does for a moment while it disappears.
    init(emptyHardware: Void) {
        hardwareFormat = AVAudioFormat()
    }

    func installTap(format: AVAudioFormat, block _: @escaping AVAudioNodeTapBlock) throws {
        let real = hardwareFormat.sampleRate > 0 ? hardwareFormat : nodeFormat
        guard format.sampleRate == real.sampleRate, format.channelCount == real.channelCount else {
            refused += 1
            throw NSError(domain: "com.apple.coreaudio.avfaudio", code: -10868)
        }
        tapped = format
    }

    func removeTap() { tapped = nil }
    func start() throws { started = true }
}

private let transcriptFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

/// The device classes LightPod is used with, as each delivers sound.
private let deviceClasses: [(name: String, rate: Double, channels: AVAudioChannelCount, interleaved: Bool)] = [
    ("Yeti Stereo Microphone (USB, stereo 48 kHz)", 48_000, 2, false),
    ("Yeti Stereo Microphone in Studio (stereo 96 kHz)", 96_000, 2, false),
    ("MacBook Pro Microphone (built-in, mono 48 kHz)", 48_000, 1, true),
    ("Samsung Go Mic receiver (USB wireless, mono 48 kHz)", 48_000, 1, true),
    ("Samsung Go Mic receiver at 44.1 kHz (mono)", 44_100, 1, true),
    ("iPhone 16 Continuity Microphone (mono 24 kHz)", 24_000, 1, true),
    ("iPhone 16 Continuity Microphone, narrowband (mono 16 kHz)", 16_000, 1, true),
]

@Test(arguments: deviceClasses.indices)
func everyDeviceClassStartsInItsOwnFormatAndConvertsToTranscriptMono(_ index: Int) throws {
    let device = deviceClasses[index]
    let mic = FakeMic(rate: device.rate, channels: device.channels, interleaved: device.interleaved)
    let mono = Collected()
    let chosen = try MicrophoneTap.start(mic) {
        try MicrophoneTap.converting(from: $0, to: transcriptFormat, native: { _ in }) { mono.add($0) }
    }
    #expect(chosen.sampleRate == device.rate, "\(device.name): tapped at the device's own rate")
    #expect(chosen.channelCount == device.channels, "\(device.name): tapped with the device's own channels")
    #expect(mic.started && mic.refused == 0, "\(device.name): never offered the placeholder the device refuses")

    // One second of the device's sound comes out as one second of 16 kHz mono for the transcript.
    let tap = try MicrophoneTap.converting(from: chosen, to: transcriptFormat, native: { _ in }) { mono.add($0) }
    var total = 0
    for _ in 0..<10 {
        let frames = AVAudioFrameCount(device.rate / 10)
        let buffer = AVAudioPCMBuffer(pcmFormat: chosen, frameCapacity: frames)!
        buffer.frameLength = frames
        tap(buffer, AVAudioTime(hostTime: 0))
        total = mono.count
    }
    #expect(abs(total - 16_000) < 400, "\(device.name): \(total) samples for one second at 16 kHz")
}

@Test func aDeviceWhoseHardwareSideReadsEmptyFallsBackToTheNodeFormat() throws {
    let mic = FakeMic(emptyHardware: ())
    let chosen = try MicrophoneTap.start(mic) { _ in { _, _ in } }
    #expect(chosen.sampleRate == 44_100 && mic.started)
}

@Test func aMicThatRefusesEveryFormatThrowsAndLeavesNoTap() {
    final class Refusing: MicrophoneInput {
        let hardwareFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let nodeFormat = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        var tapCount = 0
        func installTap(format _: AVAudioFormat, block _: @escaping AVAudioNodeTapBlock) throws { tapCount += 1 }
        func removeTap() { tapCount -= 1 }
        func start() throws { throw NSError(domain: "com.apple.coreaudio.avfaudio", code: -10868) }
    }
    let mic = Refusing()
    #expect(throws: (any Error).self) { try MicrophoneTap.start(mic) { _ in { _, _ in } } }
    #expect(mic.tapCount == 0, "each refused try removes its tap")
}

@Test func theContinuityIPhoneLeavingFallsBackToTheSystemDefaultAndComesBack() {
    let builtIn = AudioDevice(id: 103, uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", inputChannels: 1, outputChannels: 0)
    let iPhone = AudioDevice(id: 123, uid: "continuity-iphone", name: "iPhone 16 Microphone", inputChannels: 1, outputChannels: 0)
    let choice = InputChoice.device(uid: iPhone.uid, name: iPhone.name)

    let away = InputSelection.resolve(choice, devices: [builtIn], systemDefaultUID: builtIn.uid)
    #expect(away.device == builtIn)
    #expect(away.notice?.contains("iPhone 16 Microphone isn't connected") == true)

    let back = InputSelection.resolve(choice, devices: [builtIn, iPhone], systemDefaultUID: builtIn.uid)
    #expect(back.device == iPhone && back.notice == nil)
}

/// The real thing, on whatever is plugged in: `LIGHTPOD_REAL_MIC=1 swift test --filter everyAttachedMicrophone`.
/// Each input starts at its current rate and again at its highest (as High and Studio raise it), then the rate is put back.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LIGHTPOD_REAL_MIC"] == "1"))
func everyAttachedMicrophoneStartsAtEveryRateHQAsksFor() async throws {
    let hardware = CoreAudioHardware()
    for device in hardware.devices().filter(\.hasInput) {
        let original = hardware.nominalSampleRate(uid: device.uid)
        let highest = hardware.inputFormats(uid: device.uid).map(\.sampleRate).max()
        for rate in Set([original, highest].compactMap { $0 }).sorted() {
            if rate != hardware.nominalSampleRate(uid: device.uid) {
                hardware.setNominalSampleRate(rate, uid: device.uid)
                try await Task.sleep(for: .milliseconds(500))
            }
            let mono = Collected()
            let capture = AudioCapture(sink: { _, samples in mono.add(samples) })
            do {
                try capture.startMicrophone(device: device.id)
                try await Task.sleep(for: .milliseconds(600))
                let format = capture.nativeFormat.map { "\($0.channelCount) ch \($0.sampleRate) Hz" } ?? "-"
                print("REAL \(device.name) @\(rate): \(format), \(mono.count) mono samples")
                #expect(capture.microphoneRunning, "\(device.name) at \(rate) Hz runs")
                #expect(mono.count > 0, "\(device.name) at \(rate) Hz delivers sound")
            } catch {
                Issue.record("\(device.name) at \(rate) Hz didn't start: \(error)")
            }
            capture.stopMicrophone()
        }
        if let original, hardware.nominalSampleRate(uid: device.uid) != original {
            hardware.setNominalSampleRate(original, uid: device.uid)
        }
    }
}

private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var samples = 0
    func add(_ chunk: [Float]) { lock.withLock { samples += chunk.count } }
    var count: Int { lock.withLock { samples } }
}
