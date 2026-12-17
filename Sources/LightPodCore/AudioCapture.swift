import AudioToolbox
import AVFoundation
import Foundation
import ScreenCaptureKit

public enum Speaker: String, Sendable {
    case guest = "Guest"
    case me = "Me"
}

/// Two separate 16 kHz mono streams: the Mac's own audio output (the guest, via ScreenCaptureKit, no virtual
/// driver) and the microphone (you). Kept apart so the transcript is labelled by source, not by diarisation.
/// Each starts on its own, so Just me runs the microphone without ever touching ScreenCaptureKit.
public final class AudioCapture: NSObject, SCStreamOutput, @unchecked Sendable {
    public typealias Sink = @Sendable (Speaker, [Float]) -> Void
    /// The microphone exactly as the hardware delivers it (its own rate and channels), before any conversion.
    public typealias NativeSink = @Sendable (AVAudioPCMBuffer) -> Void

    private let sink: Sink
    private let native: NativeSink
    private var engine: AVAudioEngine?
    private var configObserver: NSObjectProtocol?
    private var stream: SCStream?
    private let audioQueue = DispatchQueue(label: "lightpod.system-audio")
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    /// Called when macOS stops the microphone under LightPod (unplugged, switched, its format changed).
    public var onMicrophoneLost: (@Sendable () -> Void)?

    public init(sink: @escaping Sink, native: @escaping NativeSink = { _ in }) {
        self.sink = sink
        self.native = native
    }

    public var microphoneRunning: Bool { engine?.isRunning ?? false }
    public var systemAudioRunning: Bool { stream != nil }
    /// The format the microphone is delivering now, nil when it is not running.
    public private(set) var nativeFormat: AVAudioFormat?
    public private(set) var microphoneDevice: UInt32?

    public func stop() async {
        stopMicrophone()
        await stopSystemAudio()
    }

    public func stopSystemAudio() async {
        try? await stream?.stopCapture()
        stream = nil
    }

    public func stopMicrophone() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        nativeFormat = nil
        microphoneDevice = nil
    }

    /// Starts (or restarts) the microphone on `device`, a CoreAudio device id; nil uses the system default.
    /// A fresh engine each time: an engine keeps the device and format it first saw.
    public func startMicrophone(device: UInt32? = nil) throws {
        stopMicrophone()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if var id = device {
            let status = input.withAudioUnit { unit in
                unit.map { AudioUnitSetProperty($0, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id,
                                                UInt32(MemoryLayout<UInt32>.size)) } ?? noErr
            }
            guard status == noErr else { throw CaptureError.deviceRefused(status) }
        }
        let format = try MicrophoneTap.start(EngineInput(engine: engine)) { [target, sink, native] format in
            try MicrophoneTap.converting(from: format, to: target, native: native) { sink(.me, $0) }
        }
        self.engine = engine
        nativeFormat = format
        microphoneDevice = device
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                                queue: nil) { [weak self] _ in self?.onMicrophoneLost?() }
    }

    /// Asks macOS for Screen Recording the first time; only Interview mode calls this.
    public func startSystemAudio() async throws {
        guard stream == nil else { return }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else { throw CaptureError.noDisplay }
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 16_000
        config.channelCount = 1
        // Video cannot be switched off; keep it as small and rare as allowed.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: config, delegate: nil)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        try await stream.startCapture()
        self.stream = stream
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, let samples = sampleBuffer.monoFloats() else { return }
        sink(.guest, samples)
    }

    enum CaptureError: LocalizedError {
        case noConverter, noDisplay, noInput, deviceRefused(OSStatus)

        var errorDescription: String? {
            switch self {
            case .noConverter: "its sound format can't be converted"
            case .noDisplay: "no display was found"
            case .noInput: "the microphone isn't sending any sound"
            case let .deviceRefused(status): "macOS wouldn't switch to that microphone (\(status))"
            }
        }
    }
}

/// The two things the tap format comes from, and the calls that can refuse it, so a test can stand in a device.
protocol MicrophoneInput {
    /// What the device itself delivers (its own rate and channels).
    var hardwareFormat: AVAudioFormat { get }
    /// What the input node reports on its output side.
    var nodeFormat: AVAudioFormat { get }
    func installTap(format: AVAudioFormat, block: @escaping AVAudioNodeTapBlock) throws
    func removeTap()
    func start() throws
}

enum MicrophoneTap {
    /// Taps the microphone in the device's own format, converting afterwards, and never forces one the device refuses.
    /// After the device is switched on a fresh engine, the node's output side still reports a placeholder (2 ch,
    /// 44.1 kHz) that no real mic delivers, and a tap in it fails with -10868; the hardware side is the truth.
    /// The node's format stays as a second try for a device whose hardware side reads empty.
    static func start(_ input: some MicrophoneInput,
                      tap: (AVAudioFormat) throws -> AVAudioNodeTapBlock) throws -> AVAudioFormat {
        var lastError: Error = AudioCapture.CaptureError.noInput
        for format in candidates(hardware: input.hardwareFormat, node: input.nodeFormat) {
            do {
                try input.installTap(format: format, block: try tap(format))
                try input.start()
                return format
            } catch {
                input.removeTap()
                lastError = error
            }
        }
        throw lastError
    }

    /// Hands each buffer on untouched (`native`, for the master) and as 16 kHz mono (`mono`, for the transcript),
    /// whatever rate and channel count the device sends.
    static func converting(from format: AVAudioFormat, to target: AVAudioFormat, native: @escaping AudioCapture.NativeSink,
                           mono: @escaping @Sendable ([Float]) -> Void) throws -> AVAudioNodeTapBlock {
        guard let converter = AVAudioConverter(from: format, to: target) else { throw AudioCapture.CaptureError.noConverter }
        converter.downmix = true
        return { buffer, _ in
            native(buffer)
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / format.sampleRate) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var fed = false
            converter.convert(to: out, error: nil) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            guard let data = out.floatChannelData?[0] else { return }
            mono(Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength))))
        }
    }

    static func candidates(hardware: AVAudioFormat, node: AVAudioFormat) -> [AVAudioFormat] {
        var list: [AVAudioFormat] = []
        for format in [hardware, node] where format.sampleRate > 0 && format.channelCount > 0 {
            if !list.contains(where: { $0.sampleRate == format.sampleRate && $0.channelCount == format.channelCount }) {
                list.append(format)
            }
        }
        return list
    }
}

private struct EngineInput: MicrophoneInput {
    let engine: AVAudioEngine

    var hardwareFormat: AVAudioFormat { engine.inputNode.inputFormat(forBus: 0) }
    var nodeFormat: AVAudioFormat { engine.inputNode.outputFormat(forBus: 0) }

    func installTap(format: AVAudioFormat, block: @escaping AVAudioNodeTapBlock) throws {
        // The throwing replacement for installTap (macOS 27) has no Swift overlay yet, only this refined import.
        try engine.inputNode.__installTap(onBus: 0, bufferSize: 1_600, format: format, error: (), block: block)
    }

    func removeTap() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    func start() throws {
        engine.prepare()
        try engine.start()
    }
}

private extension CMSampleBuffer {
    func monoFloats() -> [Float]? {
        var list = AudioBufferList()
        var block: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            self, bufferListSizeNeededOut: nil, bufferListOut: &list, bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: &block)
        guard status == noErr, let data = list.mBuffers.mData else { return nil }
        let count = Int(list.mBuffers.mDataByteSize) / MemoryLayout<Float>.size
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: count))
    }
}
