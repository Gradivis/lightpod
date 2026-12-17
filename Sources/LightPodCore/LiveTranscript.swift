import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import SwiftUI

public struct TranscriptLine: Identifiable, Sendable {
    public let id = UUID()
    public let speaker: Speaker
    /// Seconds into the session.
    public let at: TimeInterval
    public internal(set) var text: String
    public internal(set) var latencyMs: Int
    public internal(set) var isFinal: Bool
}

/// Ties capture, devices, levels, recording, segmentation and the transcriber together.
/// `open()` starts the meters at launch (the microphone always, the guest only in Interview) and follows the audio
/// devices from then on; `toggle()` is the one big button: it records (Focus, raw audio, transcript) and stops again,
/// leaving the meters running. A phrase shows as interim text while it is still running and is replaced in place
/// when it finishes.
@MainActor
public final class LiveTranscript: ObservableObject {
    @Published public private(set) var lines: [TranscriptLine] = []
    @Published public private(set) var phase = RecorderPhase.ready
    @Published public private(set) var mode: RecordingMode
    @Published public private(set) var problem: Problem?
    @Published public private(set) var note: String?
    @Published public private(set) var levels: [Speaker: Float] = [:]
    @Published public private(set) var glow = GlowMeter.glow(-100)
    /// The smoothed mic peak in dBFS, for the mic guide.
    @Published public private(set) var levelDB: Float = -100
    @Published public private(set) var recordingStartedAt: Date?
    @Published public private(set) var focusStatus = FocusStatus.checking
    @Published public private(set) var sessionFolder: URL?
    @Published public private(set) var lastDuration: TimeInterval?

    @Published public private(set) var devices: [AudioDevice] = []
    @Published public private(set) var inputChoice: InputChoice
    @Published public private(set) var activeInput: AudioDevice?
    @Published public private(set) var defaultOutput: AudioDevice?
    /// Plain words when the mic in use is not the one chosen, or there is none.
    @Published public private(set) var deviceNotice: String?
    @Published public private(set) var muted = false
    @Published public private(set) var inputVolume: Float?
    @Published public private(set) var outputVolume: Float?

    @Published public private(set) var hq: HQLevel
    /// What the HQ file holds (while recording) or will hold (before), nil at Standard.
    @Published public private(set) var masterFormat: StreamFormat?
    @Published public private(set) var transcribeLive: Bool
    @Published public private(set) var clipCount = 0
    /// When the recording was paused; nil while it runs.
    @Published public private(set) var pausedAt: Date?
    /// Seconds into the session, in the order they were added.
    @Published public private(set) var markers: [TimeInterval] = []
    /// The mic is at or near full scale (any mode, recording or not), held a few seconds so it can be read.
    @Published public private(set) var tooLoud = false
    /// Studio found no signal from the mic: the view asks before recording.
    @Published public private(set) var silentStartWarning = false
    /// A plain-words note when choosing one setting moved another (HQ and Interview).
    @Published public private(set) var settingsNotice: String?
    /// A stop that kept nothing because the recording was too short; clears itself after a few seconds.
    @Published public private(set) var tooShortNotice: String?
    @Published public private(set) var microphoneAllowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    @Published public private(set) var screenRecordingAllowed = CGPreflightScreenCaptureAccess()

    private let defaults: UserDefaults
    private let engine: Engine
    private let hardware: AudioHardware
    private var transcriber: (any Transcriber)?
    private var capture: AudioCapture?
    private let pipeline = Pipeline()
    private var meterTask: Task<Void, Never>?
    private var glowMeter = GlowMeter()
    /// The mic alone, for the mic guide (the glow follows the louder of mic and guest).
    private var micMeter = GlowMeter()
    private var clipWarning = ClipWarning()
    private var recorder: SessionRecorder?
    /// The session clock's zero: moved on by each pause, so session time leaves pauses out.
    private var startedAt = Date()
    /// When the recording really began, for the transcript's heading.
    private var began = Date()
    private var open: [PhraseKey: (line: Int, samples: Int)] = [:]
    private var closed: Set<PhraseKey> = []
    /// Phrase ids restart with each recording, so a late result is matched to its recording by this.
    private var session = 0
    private var inputsTask: Task<Void, Never>?
    private var observing = false
    private var changeTask: Task<Void, Never>?
    private var lastSignal: Date?
    /// The mic's sample rate before Studio or High raised it, put back when the recording stops.
    private var restoreRate: (uid: String, rate: Double)? {
        didSet {
            if let restoreRate {
                defaults.set(["uid": restoreRate.uid, "rate": restoreRate.rate], forKey: Self.restoreRateKey)
            } else {
                defaults.removeObject(forKey: Self.restoreRateKey)
            }
        }
    }
    private var terminateObserver: NSObjectProtocol?
    private var transcribing = true

    static let transcribeKey = "transcribeLiveInHQ"
    /// A sample rate LightPod raised and has not put back yet, kept across a crash or quit.
    static let restoreRateKey = "restoreSampleRate"

    public init(defaults: UserDefaults = .standard, engine: Engine = .parakeetV3, hardware: AudioHardware = CoreAudioHardware()) {
        self.defaults = defaults
        self.engine = engine
        self.hardware = hardware
        mode = RecordingMode.load(from: defaults)
        inputChoice = InputChoice.load(from: defaults)
        hq = HQLevel.load(from: defaults)
        transcribeLive = defaults.object(forKey: Self.transcribeKey) as? Bool ?? true
        if mode.capturesGuest, hq.keepsMaster { hq = .standard }
    }

    /// Starts the meters and follows the audio devices. Safe to call again: it retries whatever is not running yet.
    public func open() async {
        if !observing {
            observing = true
            hardware.observeChanges { [weak self] in Task { @MainActor in self?.hardwareChanged() } }
            if let saved = defaults.dictionary(forKey: Self.restoreRateKey), let uid = saved["uid"] as? String,
               let rate = saved["rate"] as? Double {
                hardware.setNominalSampleRate(rate, uid: uid)
                defaults.removeObject(forKey: Self.restoreRateKey)
            }
            terminateObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                                                       queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let restore = self.restoreRate else { return }
                    self.hardware.setNominalSampleRate(restore.rate, uid: restore.uid)
                    self.restoreRate = nil
                }
            }
        }
        refreshDevices()
        await startInputs()
        if meterTask == nil {
            meterTask = Task { [weak self, pipeline] in
                let tick = 0.08
                while !Task.isCancelled {
                    let reading = pipeline.read()
                    self?.show(reading, dt: tick)
                    try? await Task.sleep(for: .milliseconds(Int(tick * 1_000)))
                }
            }
        }
        await refreshFocus()
    }

    public func setMode(_ new: RecordingMode) async {
        guard phase.canChangeMode, new != mode else { return }
        let settled = CaptureSettings.choosing(new, with: hq)
        mode = new
        new.save(to: defaults)
        setHQValue(settled.hq)
        settingsNotice = settled.notice
        if problem != .microphoneRefused { problem = nil }
        await startInputs()
    }

    public func setHQ(_ level: HQLevel) async {
        guard phase.canChangeMode, level != hq else { return }
        let settled = CaptureSettings.choosing(level, in: mode)
        setHQValue(level)
        settingsNotice = settled.notice
        if settled.mode != mode {
            mode = settled.mode
            mode.save(to: defaults)
            if problem != .microphoneRefused { problem = nil }
            await startInputs()
        }
    }

    /// What the master would hold at `level`: the live format for the chosen notch, the mic's best for the others.
    public func masterFormat(for level: HQLevel) -> StreamFormat? {
        guard level.keepsMaster else { return nil }
        return level == hq ? masterFormat : activeInput.flatMap { level.masterFormat(from: hardware.inputFormats(uid: $0.uid)) }
    }

    public func setTranscribeLive(_ on: Bool) {
        transcribeLive = on
        defaults.set(on, forKey: Self.transcribeKey)
    }

    public func dismissSettingsNotice() { settingsNotice = nil }

    // MARK: Devices

    public func chooseInput(_ choice: InputChoice) async {
        inputChoice = choice
        choice.save(to: defaults)
        await startInputs()
    }

    /// The Mac's sound output, which is where the guest plays and what Interview captures.
    public func chooseOutput(_ device: AudioDevice) {
        hardware.setDefaultDevice(uid: device.uid, .output)
        refreshDevices()
    }

    public func toggleMute() {
        muted.toggle()
        pipeline.setMuted(muted)
    }

    public func setInputVolume(_ value: Float) {
        guard let uid = activeInput?.uid, inputVolume != nil else { return }
        hardware.setVolume(value, uid: uid, .input)
        inputVolume = value
    }

    public func setOutputVolume(_ value: Float) {
        guard let uid = defaultOutput?.uid, outputVolume != nil else { return }
        hardware.setVolume(value, uid: uid, .output)
        outputVolume = value
    }

    /// Picks up volume changes made elsewhere (the menu bar, the keyboard) and permission changes.
    public func refreshVolumes() {
        inputVolume = activeInput.flatMap { hardware.volume(uid: $0.uid, .input) }
        outputVolume = defaultOutput.flatMap { hardware.volume(uid: $0.uid, .output) }
        microphoneAllowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        screenRecordingAllowed = CGPreflightScreenCaptureAccess()
    }

    public func refreshFocus() async {
        guard !phase.isRecording else { return }
        let status = FocusStatus.from(installed: await Focus.installedShortcuts())
        if !phase.isRecording { focusStatus = status }
    }

    /// Devices came or went, or a default changed: settle once the burst of notifications is over.
    private func hardwareChanged() {
        changeTask?.cancel()
        changeTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            refreshDevices()
            await startInputs()
        }
    }

    private func refreshDevices() {
        devices = hardware.devices()
        let outputUID = hardware.defaultDeviceUID(.output)
        defaultOutput = devices.first { $0.uid == outputUID && $0.hasOutput }
        if !hq.keepsMaster { masterFormat = nil }
    }

    // MARK: Recording

    /// The big button and the Space bar.
    public func toggle() async {
        switch phase.action {
        case .start: await startRecording(checkSignal: true)
        case .stop: await stopRecording()
        case nil: return
        }
    }

    /// After Studio's no-signal warning.
    public func recordAnyway() async {
        silentStartWarning = false
        guard phase.action == .start else { return }
        await startRecording(checkSignal: false)
    }

    public func cancelSilentStart() { silentStartWarning = false }

    private func startRecording(checkSignal: Bool) async {
        if checkSignal, hq == .studio, StudioCheck.needsWarning(lastSignal: lastSignal) {
            silentStartWarning = true
            return
        }
        phase = phase.after(.pressed)
        problem = nil
        settingsNotice = nil
        tooShortNotice = nil
        let wish = await prepareMaster()
        await startInputs()
        guard let capture, capture.microphoneRunning, !mode.capturesGuest || capture.systemAudioRunning else {
            if problem == nil, activeInput == nil { problem = .microphoneDidNotStart("No microphone is connected") }
            await restoreSampleRate()
            phase = phase.after(.failed)
            return
        }
        transcribing = !hq.keepsMaster || transcribeLive
        if transcribing {
            do {
                if transcriber == nil {
                    note = "Getting the transcriber ready (the first time takes about a minute)…"
                    let models = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("LightPod/Models")
                    transcriber = try await engine.load(modelsDirectory: models)
                }
            } catch {
                note = nil
                problem = .couldNotStart("The transcriber didn't load. It downloads once and needs the internet for that: \(error.localizedDescription)")
                await restoreSampleRate()
                phase = phase.after(.failed)
                return
            }
        }
        do {
            let recorder = try SessionRecorder(speakers: mode.speakers, master: hq.keepsMaster, masterWish: wish)
            self.recorder = recorder
            sessionFolder = recorder.folder
            lines = []; open = [:]; closed = []
            session += 1
            lastDuration = nil
            clipCount = 0
            pausedAt = nil
            markers = []
            startedAt = Date()
            began = startedAt
            recordingStartedAt = startedAt
            masterFormat = hq.keepsMaster ? capture.nativeFormat.map { SessionRecorder.masterFileFormat(arriving: $0, wish: wish) } : nil
            pipeline.begin(recorder, transcribe: transcribing, master: hq.keepsMaster)
            phase = phase.after(.started)
            note = nil
            let generation = session
            let on = await Focus.run(Focus.onShortcut)
            // Stopped (or stopped and restarted) while the shortcut ran: that stop could not turn this Focus off.
            if session == generation, phase == .recording {
                focusStatus = focusStatus.afterTurningOn(succeeded: on)
            } else if on {
                await Focus.run(Focus.offShortcut)
            }
        } catch {
            note = nil
            problem = .couldNotStart("LightPod couldn't make the folder for this recording: \(error.localizedDescription)")
            await restoreSampleRate()
            phase = phase.after(.failed)
        }
    }

    /// Ends the recording and keeps the meters running.
    private func stopRecording() async {
        phase = phase.after(.pressed)
        pipeline.end()
        if transcribing { saveTranscript() }
        let folder = recorder?.folder
        recorder?.close()
        recorder = nil
        let discarded = folder.map { SessionRecorder.discardIfTooShort($0) } ?? false
        lastDuration = discarded ? nil : sessionTime()
        recordingStartedAt = nil
        pausedAt = nil
        let focusWasOn = focusStatus == .on
        if focusStatus == .on || focusStatus == .off { focusStatus = .setUp }
        await restoreSampleRate()
        phase = phase.after(discarded ? .discarded : .stopped)
        if discarded { showTooShortNotice() }
        // After the stop, so a slow or stuck Shortcuts can never hold the button.
        if focusWasOn { Task { await Focus.run(Focus.offShortcut) } }
    }

    private func showTooShortNotice() {
        let text = "Under \(Int(SessionRecorder.minimumKeptDuration)) seconds, not saved."
        tooShortNotice = text
        Task {
            try? await Task.sleep(for: .seconds(4))
            if tooShortNotice == text { tooShortNotice = nil }
        }
    }

    /// Pause (P) and carry on. Paused, nothing is recorded; the files and the clock pick up where they left off, so
    /// the pause is not in the recording. The Focus stays on.
    public func togglePause() {
        guard phase == .recording else { return }
        if let pausedAt {
            let gap = Date().timeIntervalSince(pausedAt)
            pipeline.resume()
            startedAt += gap
            recordingStartedAt = startedAt
            self.pausedAt = nil
        } else {
            pausedAt = Date()
            for (speaker, event) in pipeline.pause() {
                Task { await transcribe(event, from: speaker) }
            }
        }
    }

    /// A timestamp to find later (K): saved at once in `markers.txt` and shown in the transcript and the Library.
    public func addMarker() {
        guard phase == .recording else { return }
        markers.append(sessionTime())
        recorder?.saveMarkers(markers)
        if transcribing { saveTranscript() }
    }

    /// Seconds into the recording, leaving out pauses.
    private func sessionTime() -> TimeInterval {
        (pausedAt ?? Date()).timeIntervalSince(startedAt)
    }

    /// High and Studio: the device's best format for the notch, raising its sample rate if it is below that.
    private func prepareMaster() async -> StreamFormat? {
        guard hq.keepsMaster, let device = activeInput else { return nil }
        let wish = hq.masterFormat(from: hardware.inputFormats(uid: device.uid))
        if let wish, let current = hardware.nominalSampleRate(uid: device.uid), current != wish.sampleRate,
           hardware.setNominalSampleRate(wish.sampleRate, uid: device.uid) {
            restoreRate = (device.uid, current)
            capture?.stopMicrophone()
            // The new rate lands a moment later; starting before it would open the master at the old rate.
            for _ in 0..<20 where hardware.nominalSampleRate(uid: device.uid) != wish.sampleRate {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        return wish
    }

    private func restoreSampleRate() async {
        guard let restore = restoreRate else { return }
        restoreRate = nil
        if hardware.setNominalSampleRate(restore.rate, uid: restore.uid) {
            capture?.stopMicrophone()
            await startInputs()
        }
    }

    // MARK: Inputs

    /// One at a time: starting the guest stream awaits ScreenCaptureKit, and an overlapping call (Space at launch, a
    /// mode switch, a device change) must neither start a second stream nor leave one running in Just me.
    private func startInputs() async {
        let previous = inputsTask
        let task = Task {
            await previous?.value
            await reconcileInputs()
        }
        inputsTask = task
        await task.value
    }

    private func reconcileInputs() async {
        let capture = self.capture ?? makeCapture()
        let resolution = InputSelection.resolve(inputChoice, devices: devices, systemDefaultUID: hardware.defaultDeviceUID(.input))
        activeInput = resolution.device
        deviceNotice = resolution.notice
        if let device = resolution.device {
            if !capture.microphoneRunning || capture.microphoneDevice != device.id {
                pipeline.interrupted()
                if hq.keepsMaster, let recorder {
                    recorder.setMasterWish(hq.masterFormat(from: hardware.inputFormats(uid: device.uid)))
                }
                if await requestMicrophone() {
                    do {
                        try capture.startMicrophone(device: device.id)
                        if case .microphoneDidNotStart = problem { problem = nil }
                    } catch {
                        problem = .microphoneDidNotStart("\(device.name) didn't start: \(error.localizedDescription)")
                        // A mic that is half gone (an iPhone walking away) can refuse to start; the system default keeps
                        // the recording going, and the choice is kept, so the next device change tries it again.
                        let fallback = InputSelection.resolve(.systemDefault, devices: devices,
                                                              systemDefaultUID: hardware.defaultDeviceUID(.input)).device
                        if let fallback, fallback.id != device.id, (try? capture.startMicrophone(device: fallback.id)) != nil {
                            activeInput = fallback
                            deviceNotice = "\(device.name) didn't start, so LightPod is using \(fallback.name)."
                            problem = nil
                        }
                    }
                } else {
                    problem = .microphoneRefused
                }
            }
        } else {
            pipeline.interrupted()
            capture.stopMicrophone()
        }
        if mode.capturesGuest, !capture.systemAudioRunning {
            do {
                try await capture.startSystemAudio()
            } catch {
                if problem == nil { problem = Problem.guestAudio(error) }
            }
        }
        if !mode.capturesGuest, capture.systemAudioRunning {
            await capture.stopSystemAudio()
        }
        if hq.keepsMaster, !phase.isRecording {
            masterFormat = activeInput.flatMap { hq.masterFormat(from: hardware.inputFormats(uid: $0.uid)) }
        }
        refreshVolumes()
    }

    private func makeCapture() -> AudioCapture {
        let capture = AudioCapture(sink: { [weak self, pipeline] speaker, samples in
            for event in pipeline.feed(samples, from: speaker) {
                Task { await self?.transcribe(event, from: speaker) }
            }
        }, native: { [pipeline] buffer in pipeline.feedNative(buffer) })
        capture.onMicrophoneLost = { [weak self] in Task { @MainActor in self?.hardwareChanged() } }
        self.capture = capture
        return capture
    }

    private func requestMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        default: false
        }
    }

    private func setHQValue(_ level: HQLevel) {
        hq = level
        level.save(to: defaults)
        masterFormat = level.keepsMaster ? activeInput.flatMap { level.masterFormat(from: hardware.inputFormats(uid: $0.uid)) } : nil
    }

    /// The glow follows the louder of the streams in use; the meters stay separate. Muted, the mic reads silent.
    private func show(_ reading: Pipeline.Reading, dt: TimeInterval) {
        levels = reading.levels
        let peak = mode.speakers.compactMap { reading.peaks[$0] }.max() ?? 0
        glow = glowMeter.update(peakDB: GlowMeter.dBFS(peak), dt: dt)
        _ = micMeter.update(peakDB: GlowMeter.dBFS(reading.peaks[.me] ?? 0), dt: dt)
        levelDB = micMeter.smoothedDB
        if GlowMeter.dBFS(reading.peaks[.me] ?? 0) > StudioCheck.signalFloor { lastSignal = Date() }
        if reading.clips != clipCount, phase.isRecording { clipCount = reading.clips }
        let loud = clipWarning.update(peakDB: GlowMeter.dBFS(reading.peaks[.me] ?? 0), clips: reading.clips, dt: dt)
        if loud != tooLoud { tooLoud = loud }
    }

    private func transcribe(_ event: PhraseEvent, from speaker: Speaker) async {
        guard let transcriber else { return }
        let generation = session
        let started = ContinuousClock.now
        let text = (try? await transcriber.transcribe(event.samples)) ?? ""
        let elapsed = ContinuousClock.now - started
        let ms = Int(elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        guard generation == session else { return }
        apply(text, ms: ms, for: event, from: speaker)
    }

    /// Results can arrive out of order: an interim one is dropped once its phrase is final or a longer cut has
    /// already landed.
    private func apply(_ text: String, ms: Int, for event: PhraseEvent, from speaker: Speaker) {
        guard recorder != nil else { return }
        let key = PhraseKey(speaker: speaker, id: event.id)
        guard !closed.contains(key) else { return }
        if !event.isFinal, let current = open[key], current.samples > event.samples.count { return }
        if event.isFinal { closed.insert(key) }
        if let current = open[key] {
            lines[current.line].text = text
            lines[current.line].latencyMs = ms
            lines[current.line].isFinal = event.isFinal
            open[key] = event.isFinal ? nil : (current.line, event.samples.count)
        } else if !text.isEmpty {
            let at = sessionTime() - Double(event.samples.count) / 16_000
            lines.append(TranscriptLine(speaker: speaker, at: max(0, at), text: text, latencyMs: ms, isFinal: event.isFinal))
            if !event.isFinal { open[key] = (lines.count - 1, event.samples.count) }
        }
        if event.isFinal { saveTranscript() }
    }

    private func saveTranscript() {
        recorder?.saveTranscript(Self.markdown(lines: lines, markers: markers, started: began))
    }

    /// `**[mm:ss] Speaker:** text` lines. A marker goes before the first line that starts after it, as
    /// `**[mm:ss] Marker n**` (no colon, so it never reads as a speaker).
    public nonisolated static func markdown(lines: [TranscriptLine], markers: [TimeInterval], started: Date) -> String {
        let stamp = DateFormatter()
        stamp.dateFormat = "d MMMM yyyy, HH:mm"
        func time(_ at: TimeInterval) -> String { String(format: "%02d:%02d", Int(at) / 60, Int(at) % 60) }
        var pending = markers.enumerated().sorted { $0.element < $1.element }
        var body: [String] = []
        func markersBefore(_ at: TimeInterval) {
            while let next = pending.first, next.element < at {
                body.append("**[\(time(next.element))] Marker \(next.offset + 1)**")
                pending.removeFirst()
            }
        }
        for line in lines where !line.text.isEmpty {
            markersBefore(line.at)
            body.append("**[\(time(line.at))] \(line.speaker.rawValue):** \(line.text)")
        }
        markersBefore(.infinity)
        return (["# LightPod session, \(stamp.string(from: started))", ""] + body).joined(separator: "\n\n") + "\n"
    }
}

struct PhraseKey: Hashable {
    let speaker: Speaker
    let id: Int
}

/// The capture-thread side: levels, mute, recording (kept on the session clock) and one segmenter per speaker,
/// touched from the capture threads.
final class Pipeline: @unchecked Sendable {
    struct Reading {
        /// 0...1 on a 60 dB scale, from the loudest buffer RMS: the meters.
        let levels: [Speaker: Float]
        /// Loudest single sample, linear 0...1: the glow.
        let peaks: [Speaker: Float]
        /// Clips on the master since recording began.
        let clips: Int
    }

    private let lock = NSLock()
    private var segmenters: [Speaker: PhraseSegmenter] = [:]
    private var rmsPeaks: [Speaker: Float] = [:]
    private var samplePeaks: [Speaker: Float] = [:]
    private var recorder: SessionRecorder?
    private var muted = false
    private var startedAt: TimeInterval = 0
    private var micTrack = AlignedTrack(rate: 16_000)
    private var masterTrack: AlignedTrack?
    private var masterShape: AVAudioFormat?
    private var keepsMaster = false
    private var clips = ClipCounter()
    /// Paused: the meters run, nothing is written or transcribed, and on resume the session clock skips the pause.
    private var pausedAt: TimeInterval?

    static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    func begin(_ recorder: SessionRecorder, transcribe: Bool = true, master: Bool = false, at start: TimeInterval = Pipeline.now()) {
        lock.withLock {
            self.recorder = recorder
            segmenters = transcribe ? [.guest: PhraseSegmenter(), .me: PhraseSegmenter()] : [:]
            startedAt = start
            micTrack = AlignedTrack(rate: 16_000)
            masterTrack = nil; masterShape = nil
            keepsMaster = master
            clips = ClipCounter()
            pausedAt = nil
        }
    }

    /// Closes the mic track with silence up to now, so a mic lost before the stop still spans the session.
    func end(at time: TimeInterval = Pipeline.now()) {
        lock.withLock {
            let elapsed = (pausedAt ?? time) - startedAt
            pausedAt = nil
            recorder?.write([], from: .me, silenceBefore: micTrack.silenceToEnd(at: elapsed))
            if var track = masterTrack { recorder?.padMaster(track.silenceToEnd(at: elapsed)) }
            recorder = nil; segmenters = [:]; masterTrack = nil; masterShape = nil
        }
    }

    /// The mic is being restarted or is gone: the next buffers are put back on the session clock.
    func interrupted() {
        lock.withLock {
            micTrack.interrupt()
            masterTrack?.interrupt()
        }
    }

    /// Returns the phrases under way, finished as if the speaker had stopped, so their text is not left hanging.
    func pause(at time: TimeInterval = Pipeline.now()) -> [(speaker: Speaker, event: PhraseEvent)] {
        lock.withLock {
            guard recorder != nil, pausedAt == nil else { return [] }
            pausedAt = time
            let silence = [Float](repeating: 0, count: Int(0.35 * Double(PhraseSegmenter.sampleRate)))
            var events: [(speaker: Speaker, event: PhraseEvent)] = []
            for speaker in segmenters.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
                events += segmenters[speaker]!.append(silence).map { (speaker, $0) }
            }
            return events
        }
    }

    func resume(at time: TimeInterval = Pipeline.now()) {
        lock.withLock {
            guard let pausedAt else { return }
            startedAt += time - pausedAt
            self.pausedAt = nil
        }
    }

    func setMuted(_ on: Bool) {
        lock.withLock { muted = on }
    }

    /// Muted, the mic is recorded as digital silence of the same length, so the timeline stays aligned.
    func feed(_ samples: [Float], from speaker: Speaker, at time: TimeInterval = Pipeline.now()) -> [PhraseEvent] {
        lock.withLock {
            let silent = speaker == .me && muted
            let samples = silent ? [Float](repeating: 0, count: samples.count) : samples
            let rms = samples.isEmpty ? 0 : (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
            let peak = samples.reduce(0) { max($0, abs($1)) }
            rmsPeaks[speaker] = max(rmsPeaks[speaker] ?? 0, rms)
            samplePeaks[speaker] = max(samplePeaks[speaker] ?? 0, peak)
            guard pausedAt == nil else { return [] }
            if let recorder {
                let pad = speaker == .me ? micTrack.silenceBefore(frames: samples.count, at: time - startedAt) : 0
                recorder.write(samples, from: speaker, silenceBefore: pad)
            }
            return segmenters[speaker]?.append(samples) ?? []
        }
    }

    /// The mic as the hardware delivers it, for the master file.
    func feedNative(_ buffer: AVAudioPCMBuffer, at time: TimeInterval = Pipeline.now()) {
        lock.withLock {
            guard keepsMaster, pausedAt == nil, let recorder, let copy = SessionRecorder.copy(buffer, silent: muted) else { return }
            let elapsed = time - startedAt
            let frames = Int(copy.frameLength)
            let rate = copy.format.sampleRate
            // A new shape (another mic) means a new part on its own clock, starting where this buffer starts.
            if masterShape.map({ !SessionRecorder.sameShape($0, copy.format) }) ?? true {
                masterShape = copy.format
                masterTrack = AlignedTrack(rate: rate, origin: max(0, elapsed - Double(frames) / rate))
            }
            let pad = masterTrack!.silenceBefore(frames: frames, at: elapsed)
            recorder.writeMaster(copy, silenceBefore: pad, elapsed: masterTrack!.origin)
            if !muted, let data = buffer.floatChannelData {
                let channels = Int(buffer.format.channelCount)
                if buffer.format.isInterleaved {
                    clips.feed(UnsafeBufferPointer(start: data[0], count: frames * channels), rate: rate * Double(channels))
                } else {
                    var loudest = [Float](repeating: 0, count: frames)
                    for channel in 0..<channels {
                        for frame in 0..<frames { loudest[frame] = max(loudest[frame], abs(data[channel][frame])) }
                    }
                    clips.feed(loudest, rate: rate)
                }
            }
        }
    }

    /// Everything since the last call.
    func read() -> Reading {
        lock.withLock {
            defer { rmsPeaks = [:]; samplePeaks = [:] }
            return Reading(levels: rmsPeaks.mapValues { max(0, min(1, (20 * log10(max($0, 1e-6)) + 60) / 60)) }, peaks: samplePeaks,
                           clips: clips.count)
        }
    }
}
