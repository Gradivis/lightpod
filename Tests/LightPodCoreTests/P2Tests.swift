import AVFoundation
import Foundation
@testable import LightPodCore
import Testing

/// CoreAudio stand-in: nothing here touches a real device.
final class FakeHardware: AudioHardware, @unchecked Sendable {
    var list: [AudioDevice] = []
    var defaults: [AudioDirection: String] = [:]
    var volumes: [String: Float] = [:]
    var formats: [String: [StreamFormat]] = [:]

    func devices() -> [AudioDevice] { list }
    func defaultDeviceUID(_ direction: AudioDirection) -> String? { defaults[direction] }
    func setDefaultDevice(uid: String, _ direction: AudioDirection) -> Bool { defaults[direction] = uid; return true }
    func volume(uid: String, _: AudioDirection) -> Float? { volumes[uid] }
    func setVolume(_ value: Float, uid: String, _: AudioDirection) { volumes[uid] = value }
    func inputFormats(uid: String) -> [StreamFormat] { formats[uid] ?? [] }
    func nominalSampleRate(uid _: String) -> Double? { 48_000 }
    func setNominalSampleRate(_: Double, uid _: String) -> Bool { false }
    func observeChanges(_: @escaping @Sendable () -> Void) {}
}

private let yeti = AudioDevice(id: 1, uid: "yeti", name: "Yeti Stereo Microphone", inputChannels: 2, outputChannels: 2)
private let builtIn = AudioDevice(id: 2, uid: "builtin", name: "MacBook Pro Microphone", inputChannels: 1, outputChannels: 0)
private let speakers = AudioDevice(id: 3, uid: "speakers", name: "MacBook Pro Speakers", inputChannels: 0, outputChannels: 2)

private func scratchDefaults() -> (UserDefaults, String) {
    let suite = "lightpod-test-\(UUID().uuidString)"
    return (UserDefaults(suiteName: suite)!, suite)
}

private func scratchRoot() -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lightpod-test-\(UUID().uuidString)")
}

// MARK: Devices

@Test func systemDefaultFollowsWhatSystemSettingsChooses() {
    let fake = FakeHardware()
    fake.list = [yeti, builtIn, speakers]
    fake.defaults[.input] = "yeti"
    var resolved = InputSelection.resolve(.systemDefault, devices: fake.devices(), systemDefaultUID: fake.defaultDeviceUID(.input))
    #expect(resolved.device == yeti && resolved.notice == nil)
    _ = fake.setDefaultDevice(uid: "builtin", .input)
    resolved = InputSelection.resolve(.systemDefault, devices: fake.devices(), systemDefaultUID: fake.defaultDeviceUID(.input))
    #expect(resolved.device == builtIn, "changing the default in System Settings moves LightPod with it")
}

@Test func aChosenMicFallsBackWhenUnpluggedAndReturnsWhenReplugged() {
    let choice = InputChoice.device(uid: "yeti", name: "Yeti Stereo Microphone")
    #expect(InputSelection.resolve(choice, devices: [yeti, builtIn], systemDefaultUID: "builtin").device == yeti)
    let unplugged = InputSelection.resolve(choice, devices: [builtIn, speakers], systemDefaultUID: "builtin")
    #expect(unplugged.device == builtIn)
    #expect(unplugged.notice?.contains("Yeti Stereo Microphone isn't connected") == true)
    #expect(InputSelection.resolve(choice, devices: [builtIn, yeti], systemDefaultUID: "builtin").device == yeti)
}

@Test func noMicrophoneAtAllSaysSoAndKeepsTheFile() {
    let resolved = InputSelection.resolve(.systemDefault, devices: [speakers], systemDefaultUID: nil)
    #expect(resolved.device == nil)
    #expect(resolved.notice == InputSelection.noMicrophone)
    #expect(InputSelection.resolve(.systemDefault, devices: [builtIn], systemDefaultUID: "gone").device == builtIn,
            "a stale default still finds a mic")
}

@Test func theInputChoiceIsRemembered() {
    let (defaults, suite) = scratchDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(InputChoice.load(from: defaults) == .systemDefault)
    InputChoice.device(uid: "yeti", name: "Yeti").save(to: defaults)
    #expect(InputChoice.load(from: defaults) == .device(uid: "yeti", name: "Yeti"))
    InputChoice.systemDefault.save(to: defaults)
    #expect(InputChoice.load(from: defaults) == .systemDefault)
}

// MARK: Mute and the session clock

@Test func mutingWritesSilenceOfTheSameLength() throws {
    let root = scratchRoot()
    defer { try? FileManager.default.trashItem(at: root, resultingItemURL: nil) }
    let recorder = try SessionRecorder(root: root, speakers: [.me])
    let pipeline = Pipeline()
    pipeline.begin(recorder, transcribe: false, at: 100)
    let loud = [Float](repeating: 0.5, count: 1_600)
    _ = pipeline.feed(loud, from: .me, at: 100.1)
    _ = pipeline.read()
    pipeline.setMuted(true)
    _ = pipeline.feed(loud, from: .me, at: 100.2)
    #expect(pipeline.read().levels[.me] == 0, "muted reads silent on the meter")
    _ = pipeline.feed(loud, from: .me, at: 100.3)
    pipeline.end(at: 100.3)
    recorder.close()
    let file = try AVAudioFile(forReading: recorder.folder.appendingPathComponent("Me.caf"))
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    #expect(samples.count == 4_800, "every buffer is kept, so the timeline stays aligned")
    #expect(samples[0..<1_600].allSatisfy { abs($0 - 0.5) < 0.001 })
    #expect(samples[1_600...].allSatisfy { $0 == 0 })
}

@Test func aGapInTheMicIsFilledWithSilence() {
    var track = AlignedTrack(rate: 16_000)
    #expect(track.silenceBefore(frames: 1_600, at: 0.1) == 0)
    #expect(track.silenceBefore(frames: 1_600, at: 1.0) == 0, "without an interruption the device clock is trusted (no drift slivers)")
    track.interrupt()
    let pad = track.silenceBefore(frames: 1_600, at: 2.0)
    #expect(pad == 32_000 - 1_600 - 3_200, "a mic switch is filled up to the session clock")
    #expect(track.written == 32_000)
    track.interrupt()
    #expect(track.silenceBefore(frames: 1_600, at: 2.15) == 0, "jitter after a restart is not a gap")
    #expect(track.silenceToEnd(at: 3.0) == 0, "no interruption, nothing added at the end")
    track.interrupt()
    #expect(track.silenceToEnd(at: 4.0) == 64_000 - 33_600, "a mic lost before the stop still spans the session")
}

// MARK: HQ

private let yetiFormats = [StreamFormat(sampleRate: 48_000, bitDepth: 16, isFloat: false, channels: 2)]
private let interfaceFormats = [44_100.0, 48_000, 96_000, 192_000].flatMap { rate in
    [StreamFormat(sampleRate: rate, bitDepth: 16, isFloat: false, channels: 2),
     StreamFormat(sampleRate: rate, bitDepth: 24, isFloat: false, channels: 2),
     StreamFormat(sampleRate: rate, bitDepth: 24, isFloat: false, channels: 8)]
}

@Test func hqNeverClaimsMoreThanTheHardware() {
    #expect(HQLevel.standard.masterFormat(from: interfaceFormats) == nil)
    #expect(HQLevel.high.masterFormat(from: yetiFormats) == yetiFormats[0], "a Yeti is 48 kHz 16-bit, whatever the notch")
    #expect(HQLevel.studio.masterFormat(from: yetiFormats) == yetiFormats[0])
    #expect(HQLevel.high.masterFormat(from: interfaceFormats) == StreamFormat(sampleRate: 48_000, bitDepth: 24, isFloat: false, channels: 2))
    #expect(HQLevel.studio.masterFormat(from: interfaceFormats) == StreamFormat(sampleRate: 192_000, bitDepth: 24, isFloat: false, channels: 2))
    #expect(HQLevel.studio.masterFormat(from: []) == nil, "nothing reported, nothing claimed")
    #expect(yetiFormats[0].plainWords == "48 kHz, 16-bit, stereo")
    #expect(StreamFormat(sampleRate: 44_100, bitDepth: 32, isFloat: true, channels: 1).plainWords == "44.1 kHz, 32-bit float, mono")
}

@Test func theMasterFileTakesWhatArrivesAtTheDevicesDepth() {
    let arriving = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    #expect(SessionRecorder.masterFileFormat(arriving: arriving, wish: yetiFormats[0])
        == StreamFormat(sampleRate: 48_000, bitDepth: 16, isFloat: false, channels: 2))
    #expect(SessionRecorder.masterFileFormat(arriving: arriving, wish: nil)
        == StreamFormat(sampleRate: 48_000, bitDepth: 32, isFloat: true, channels: 2), "unknown depth keeps the float macOS gives")
    let wish96 = StreamFormat(sampleRate: 96_000, bitDepth: 24, isFloat: false, channels: 2)
    #expect(SessionRecorder.masterFileFormat(arriving: arriving, wish: wish96).sampleRate == 48_000,
            "the file says the rate that actually came, not the one asked for")
}

@Test func theMasterIsCrashSafeAndSplitsIntoPartsOnAMicChange() throws {
    let root = scratchRoot()
    defer { try? FileManager.default.trashItem(at: root, resultingItemURL: nil) }
    let recorder = try SessionRecorder(root: root, speakers: [.me], master: true, masterWish: yetiFormats[0])
    let pipeline = Pipeline()
    pipeline.begin(recorder, transcribe: false, master: true, at: 0)
    func buffer(rate: Double, channels: UInt32, value: Float) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!, frameCapacity: 4_800)!
        buffer.frameLength = 4_800
        for channel in 0..<Int(channels) { buffer.floatChannelData![channel].update(repeating: value, count: 4_800) }
        return buffer
    }
    pipeline.feedNative(buffer(rate: 48_000, channels: 2, value: 1.0), at: 0.1)
    pipeline.feedNative(buffer(rate: 48_000, channels: 2, value: 0.2), at: 0.2)
    pipeline.feedNative(buffer(rate: 44_100, channels: 1, value: 0.2), at: 75.0)
    #expect(pipeline.read().clips == 1)
    // Read before any close: a crash must still leave a playable file.
    Thread.sleep(forTimeInterval: 0.2)
    let first = try AVAudioFile(forReading: recorder.folder.appendingPathComponent("Me-HQ.caf"))
    #expect(first.fileFormat.sampleRate == 48_000 && first.fileFormat.channelCount == 2)
    #expect(first.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int == 16)
    #expect(first.length == 9_600)
    let names = try FileManager.default.contentsOfDirectory(atPath: recorder.folder.path)
    #expect(names.contains { $0.hasPrefix("Me-HQ part 2 (from 01-14") }, "\(names)")
    recorder.close()
}

@Test func hqIsJustMeOnly() {
    let toJustMe = CaptureSettings.choosing(.studio, in: .interview)
    #expect(toJustMe.mode == .justMe && toJustMe.notice != nil)
    #expect(CaptureSettings.choosing(.studio, in: .justMe) == (.justMe, nil))
    #expect(CaptureSettings.choosing(.standard, in: .interview) == (.interview, nil))
    let toStandard = CaptureSettings.choosing(.interview, with: .high)
    #expect(toStandard.hq == .standard && toStandard.notice != nil)
    #expect(CaptureSettings.choosing(.justMe, with: .high) == (.high, nil))
}

@Test @MainActor func theModelNeverOpensInInterviewAtHQ() {
    let (defaults, suite) = scratchDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    RecordingMode.interview.save(to: defaults)
    HQLevel.studio.save(to: defaults)
    let model = LiveTranscript(defaults: defaults, hardware: FakeHardware())
    #expect(model.mode == .interview && model.hq == .standard)
}

@Test func clipsAreCountedOncePerHalfSecond() {
    var counter = ClipCounter()
    counter.feed([0.2, 1.0, 1.0, 0.3, 1.0], rate: 10)
    #expect(counter.count == 1, "one loud moment is one clip")
    counter.feed([Float](repeating: 0.1, count: 6) + [-1.0], rate: 10)
    #expect(counter.count == 2)
}

@Test func studioWarnsWhenTheMicHasBeenSilent() {
    let now = Date()
    #expect(StudioCheck.needsWarning(lastSignal: nil, now: now))
    #expect(!StudioCheck.needsWarning(lastSignal: now.addingTimeInterval(-5), now: now))
    #expect(StudioCheck.needsWarning(lastSignal: now.addingTimeInterval(-60), now: now))
    #expect(LevelAdvice.words(peakDB: -9) == "Just right")
    #expect(LevelAdvice.words(peakDB: -1).hasPrefix("Too loud"))
}

// MARK: Focus and set-up

@Test func focusStatusReadsInPlainWords() {
    #expect(FocusStatus.from(installed: ["Capture", Focus.onShortcut, Focus.offShortcut]) == .setUp)
    #expect(FocusStatus.from(installed: ["Capture", Focus.onShortcut]) == .notSetUp)
    #expect(FocusStatus.from(installed: nil) == .notSetUp)
    #expect(FocusStatus.setUp.afterTurningOn(succeeded: true) == .on)
    #expect(FocusStatus.setUp.afterTurningOn(succeeded: false) == .off)
    #expect(FocusStatus.notSetUp.afterTurningOn(succeeded: false) == .notSetUp)
    #expect(FocusStatus.notSetUp.label == "Do Not Disturb: not set up")
    #expect(FocusStatus.setUp.label == "Do Not Disturb: set up")
    #expect(FocusStatus.off.label == "Do Not Disturb: off")
}

@Test func setUpAsksForScreenRecordingOnlyInInterview() {
    let justMe = SetupItem.checklist(microphone: true, screenRecording: false, mode: .justMe, focus: .notSetUp)
    #expect(justMe.map(\.kind) == [.microphone, .focus])
    #expect(justMe.map(\.done) == [true, false])
    let interview = SetupItem.checklist(microphone: true, screenRecording: true, mode: .interview, focus: .setUp)
    #expect(interview.map(\.kind) == [.microphone, .screenRecording, .focus])
    #expect(interview.allSatisfy { $0.done })
}

@Test func anEightChannelInterfaceStillGetsItsMaster() throws {
    let root = scratchRoot()
    defer { try? FileManager.default.trashItem(at: root, resultingItemURL: nil) }
    let wish = StreamFormat(sampleRate: 96_000, bitDepth: 24, isFloat: false, channels: 8)
    let recorder = try SessionRecorder(root: root, speakers: [.me], master: true, masterWish: wish)
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 96_000, interleaved: false,
                               channelLayout: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 8)!)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960)!
    buffer.frameLength = 960
    for channel in 0..<8 { buffer.floatChannelData![channel].update(repeating: 0.1, count: 960) }
    recorder.writeMaster(SessionRecorder.copy(buffer, silent: false)!, silenceBefore: 0, elapsed: 0)
    recorder.close()
    let file = try AVAudioFile(forReading: recorder.folder.appendingPathComponent("Me-HQ.caf"))
    #expect(file.fileFormat.channelCount == 8 && file.length == 960)
    #expect(file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int == 24)
}
