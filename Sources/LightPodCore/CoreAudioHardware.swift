import CoreAudio
import Foundation

/// The real `AudioHardware`: CoreAudio's device list, defaults, volume scalars and physical stream formats.
public final class CoreAudioHardware: AudioHardware, @unchecked Sendable {
    private let listenQueue = DispatchQueue(label: "lightpod.coreaudio-listen")
    private var listeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    public init() {}

    deinit {
        for (address, block) in listeners {
            var address = address
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, listenQueue, block)
        }
    }

    public func devices() -> [AudioDevice] {
        array(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices, of: AudioDeviceID.self).compactMap { id in
            guard let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            let outputs = channels(id, kAudioObjectPropertyScopeOutput)
            return AudioDevice(id: id, uid: uid, name: string(id, kAudioObjectPropertyName) ?? uid,
                               inputChannels: channels(id, kAudioObjectPropertyScopeInput), outputChannels: outputs,
                               isHeadphones: outputs > 0 && isHeadphones(id))
        }
    }

    public func defaultDeviceUID(_ direction: AudioDirection) -> String? {
        var id = AudioDeviceID(0)
        guard read(AudioObjectID(kAudioObjectSystemObject), defaultSelector(direction), into: &id), id != 0 else { return nil }
        return string(id, kAudioDevicePropertyDeviceUID)
    }

    public func setDefaultDevice(uid: String, _ direction: AudioDirection) -> Bool {
        guard var id = deviceID(uid) else { return false }
        var address = address(defaultSelector(direction))
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                          UInt32(MemoryLayout<AudioDeviceID>.size), &id) == noErr
    }

    /// The main element where the device has one, else the average of its per-channel elements.
    public func volume(uid: String, _ direction: AudioDirection) -> Float? {
        guard let id = deviceID(uid) else { return nil }
        let values = volumeElements(id, direction).compactMap { element -> Float? in
            var value: Float32 = 0
            return read(id, kAudioDevicePropertyVolumeScalar, scope: scope(direction), element: element, into: &value) ? value : nil
        }
        return values.isEmpty ? nil : values.reduce(0, +) / Float(values.count)
    }

    public func setVolume(_ value: Float, uid: String, _ direction: AudioDirection) {
        guard let id = deviceID(uid) else { return }
        for element in volumeElements(id, direction) {
            var address = address(kAudioDevicePropertyVolumeScalar, scope(direction), element)
            var scalar = Float32(max(0, min(1, value)))
            AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &scalar)
        }
    }

    public func inputFormats(uid: String) -> [StreamFormat] {
        guard let id = deviceID(uid) else { return [] }
        let streams = array(id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput, of: AudioStreamID.self)
        var formats: Set<StreamFormat> = []
        for stream in streams {
            for ranged in array(stream, kAudioStreamPropertyAvailablePhysicalFormats, of: AudioStreamRangedDescription.self) {
                let format = ranged.mFormat
                guard format.mFormatID == kAudioFormatLinearPCM, format.mBitsPerChannel > 0 else { continue }
                let low = ranged.mSampleRateRange.mMinimum, high = ranged.mSampleRateRange.mMaximum
                let rates = Set([low, high] + Self.commonRates.filter { $0 >= low && $0 <= high }).filter { $0 > 0 }
                for rate in rates {
                    formats.insert(StreamFormat(sampleRate: rate, bitDepth: Int(format.mBitsPerChannel),
                                                isFloat: format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                                                channels: Int(format.mChannelsPerFrame)))
                }
            }
        }
        return formats.sorted { ($0.sampleRate, $0.bitDepth) < ($1.sampleRate, $1.bitDepth) }
    }

    public func nominalSampleRate(uid: String) -> Double? {
        guard let id = deviceID(uid) else { return nil }
        var rate: Float64 = 0
        return read(id, kAudioDevicePropertyNominalSampleRate, into: &rate) ? rate : nil
    }

    public func setNominalSampleRate(_ rate: Double, uid: String) -> Bool {
        guard let id = deviceID(uid) else { return false }
        var address = address(kAudioDevicePropertyNominalSampleRate)
        var value = Float64(rate)
        return AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<Float64>.size), &value) == noErr
    }

    public func observeChanges(_ onChange: @escaping @Sendable () -> Void) {
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
            var address = address(selector)
            let block: AudioObjectPropertyListenerBlock = { _, _ in onChange() }
            if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, listenQueue, block) == noErr {
                listeners.append((address, block))
            }
        }
    }

    static let commonRates: [Double] = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000]

    // MARK: CoreAudio plumbing

    private func deviceID(_ uid: String) -> AudioDeviceID? {
        devices().first { $0.uid == uid }?.id
    }

    private func defaultSelector(_ direction: AudioDirection) -> AudioObjectPropertySelector {
        direction == .input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
    }

    private func scope(_ direction: AudioDirection) -> AudioObjectPropertyScope {
        direction == .input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput
    }

    private func volumeElements(_ id: AudioDeviceID, _ direction: AudioDirection) -> [AudioObjectPropertyElement] {
        let settable = { (element: AudioObjectPropertyElement) -> Bool in
            var address = self.address(kAudioDevicePropertyVolumeScalar, self.scope(direction), element)
            var canSet: DarwinBoolean = false
            return AudioObjectHasProperty(id, &address) && AudioObjectIsPropertySettable(id, &address, &canSet) == noErr && canSet.boolValue
        }
        if settable(kAudioObjectPropertyElementMain) { return [kAudioObjectPropertyElementMain] }
        let count = channels(id, scope(direction))
        return count > 0 ? (1...UInt32(count)).filter(settable) : []
    }

    private func channels(_ id: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Int {
        var address = address(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// Bluetooth (AirPods and the like), the built-in jack, or a device named as headphones.
    private func isHeadphones(_ id: AudioDeviceID) -> Bool {
        var transport: UInt32 = 0
        _ = read(id, kAudioDevicePropertyTransportType, into: &transport)
        if transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE { return true }
        var source: UInt32 = 0
        if read(id, kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput, into: &source),
           source == 0x6864_706E { return true } // 'hdpn'
        let lowered = (string(id, kAudioObjectPropertyName) ?? "").lowercased()
        return ["headphone", "airpods", "buds", "headset"].contains { lowered.contains($0) }
    }

    private func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                         _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    private func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var value: Unmanaged<CFString>?
        return read(object, selector, into: &value) ? value?.takeRetainedValue() as String? : nil
    }

    private func read<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                          scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                                          element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
                                          into value: inout T) -> Bool {
        var address = address(selector, scope, element)
        guard AudioObjectHasProperty(object, &address) else { return false }
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
    }

    private func array<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                           scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, of _: T.Type) -> [T] {
        var address = address(selector, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        return [T](unsafeUninitializedCapacity: Int(size) / MemoryLayout<T>.stride) { buffer, count in
            count = AudioObjectGetPropertyData(object, &address, 0, nil, &size, buffer.baseAddress!) == noErr
                ? Int(size) / MemoryLayout<T>.stride : 0
        }
    }
}
