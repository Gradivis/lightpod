import Foundation
@testable import LightPodCore
import ScreenCaptureKit
import Testing

private func scratchDefaults() -> (UserDefaults, String) {
    let suite = "lightpod-test-\(UUID().uuidString)"
    return (UserDefaults(suiteName: suite)!, suite)
}

@Test func modeDefaultsToJustMeAndIsRemembered() {
    let (defaults, suite) = scratchDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(RecordingMode.load(from: defaults) == .justMe)
    RecordingMode.interview.save(to: defaults)
    #expect(RecordingMode.load(from: defaults) == .interview)
    defaults.set("nonsense", forKey: RecordingMode.defaultsKey)
    #expect(RecordingMode.load(from: defaults) == .justMe)
}

@Test @MainActor func theModelStartsInTheRememberedMode() {
    let (defaults, suite) = scratchDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    RecordingMode.interview.save(to: defaults)
    #expect(LiveTranscript(defaults: defaults).mode == .interview)
}

@Test func justMeNeverStartsTheGuestStream() {
    #expect(!RecordingMode.justMe.capturesGuest)
    #expect(RecordingMode.justMe.speakers == [.me])
    #expect(RecordingMode.interview.capturesGuest)
    #expect(Set(RecordingMode.interview.speakers) == [.me, .guest])
}

@Test func theButtonRunsReadyRecordingSaved() {
    var phase = RecorderPhase.ready
    phase = phase.after(.pressed); #expect(phase == .starting)
    phase = phase.after(.pressed); #expect(phase == .starting, "a second press while starting is ignored")
    phase = phase.after(.started); #expect(phase == .recording)
    phase = phase.after(.pressed); #expect(phase == .stopping)
    phase = phase.after(.pressed); #expect(phase == .stopping)
    phase = phase.after(.stopped); #expect(phase == .saved)
    phase = phase.after(.pressed); #expect(phase == .starting, "saved records again")
    #expect(phase.after(.failed) == .ready)
    #expect(RecorderPhase.ready.after(.stopped) == .ready)
}

@Test func spaceStartsOrStopsAndIsIgnoredMidway() {
    #expect(RecorderPhase.ready.action == .start)
    #expect(RecorderPhase.saved.action == .start)
    #expect(RecorderPhase.recording.action == .stop)
    #expect(RecorderPhase.starting.action == nil)
    #expect(RecorderPhase.stopping.action == nil)
    #expect(RecorderPhase.ready.canChangeMode && RecorderPhase.saved.canChangeMode)
    #expect(!RecorderPhase.recording.canChangeMode && !RecorderPhase.starting.canChangeMode)
}

@Test func refusedScreenRecordingReadsAsPlainWords() {
    #expect(Problem.guestAudio(SCStreamError(.userDeclined)) == .guestAudioRefused)
    let declined = NSError(domain: "x", code: 1, userInfo: [NSLocalizedDescriptionKey: "The user declined TCCs for application, window, display capture"])
    #expect(Problem.guestAudio(declined) == .guestAudioRefused)
    #expect(Problem.guestAudioRefused.settingsURL?.absoluteString.hasSuffix("Privacy_ScreenCapture") == true)
    #expect(Problem.microphoneRefused.settingsURL?.absoluteString.hasSuffix("Privacy_Microphone") == true)
    if case .couldNotStart = Problem.guestAudio(NSError(domain: "x", code: 2)) {} else { Issue.record("other errors are not a permission") }
}

@Test func clockReadsHoursMinutesSeconds() {
    #expect(RecordingClock.format(0) == "00:00:00")
    #expect(RecordingClock.format(761.9) == "00:12:41")
    #expect(RecordingClock.format(3_725) == "01:02:05")
}

@Test func glowZonesFollowTheDBFSThresholds() {
    #expect(GlowMeter.zone(-40) == .quiet)
    #expect(GlowMeter.zone(-24) == .healthy)
    #expect(GlowMeter.zone(-12) == .healthy)
    #expect(GlowMeter.zone(-9) == .healthy)
    #expect(GlowMeter.zone(-6) == .hot)
    #expect(GlowMeter.zone(-3) == .hot)
    #expect(GlowMeter.zone(-1) == .loud)
    #expect(GlowMeter.glow(-1).colour == GlowMeter.redColour)
    #expect(GlowMeter.glow(-12).colour == GlowMeter.blueColour)
    #expect(GlowMeter.glow(-50).intensity < 0.2, "quiet is almost off")
    #expect(GlowMeter.glow(-50).colour == GlowMeter.blueColour)
    let hot = GlowMeter.glow(-6).colour
    #expect(hot.red > GlowMeter.blueColour.red && hot.blue < GlowMeter.blueColour.blue, "hot is on the way to red")
    #expect(GlowMeter.glow(-12).intensity > GlowMeter.glow(-20).intensity)
    #expect(abs(GlowMeter.dBFS(1)) < 0.001 && abs(GlowMeter.dBFS(0.5) + 6.02) < 0.01)
}

@Test func glowAttacksFastReleasesSlowAndHoldsRed() {
    var meter = GlowMeter()
    #expect(meter.update(peakDB: -12, dt: 0.08).zone == .healthy, "attack is immediate")
    #expect(meter.update(peakDB: -80, dt: 0.08).zone == .healthy, "one quiet tick does not drop it")
    var glow = meter.update(peakDB: -80, dt: 1)
    #expect(glow.zone == .quiet, "it releases within a second or so")

    glow = meter.update(peakDB: -1, dt: 0.08)
    #expect(glow.zone == .loud)
    glow = meter.update(peakDB: -30, dt: 0.3)
    #expect(glow.zone == .loud, "red holds after the peak")
    glow = meter.update(peakDB: -30, dt: 0.4)
    #expect(glow.zone != .loud, "and lets go after the hold")
}

@Test func justMeSavesOnlyTheMicTrack() throws {
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lightpod-test-\(UUID().uuidString)")
    let recorder = try SessionRecorder(root: root, speakers: RecordingMode.justMe.speakers)
    recorder.close()
    let names = try FileManager.default.contentsOfDirectory(atPath: recorder.folder.path)
    #expect(names == ["Me.caf"])
    try? FileManager.default.trashItem(at: root, resultingItemURL: nil)
}
