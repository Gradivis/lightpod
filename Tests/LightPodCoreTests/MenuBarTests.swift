import Foundation
@testable import LightPodCore
import Testing

@Test func menuBarStatusFollowsThePhaseAndPause() {
    #expect(MenuBarStatus(phase: .ready, paused: false) == .ready)
    #expect(MenuBarStatus(phase: .starting, paused: false) == .starting)
    #expect(MenuBarStatus(phase: .recording, paused: false) == .recording)
    #expect(MenuBarStatus(phase: .recording, paused: true) == .paused)
    #expect(MenuBarStatus(phase: .stopping, paused: false) == .stopping)
    #expect(MenuBarStatus(phase: .saved, paused: false) == .saved)
}

@Test func menuBarIconShowsWhenSomethingIsBeingRecorded() {
    #expect(MenuBarStatus.ready.symbol == "music.mic")
    #expect(MenuBarStatus.saved.symbol == "music.mic")
    #expect(MenuBarStatus.starting.symbol == "music.mic")
    #expect(MenuBarStatus.recording.symbol == "music.mic.circle.fill")
    #expect(MenuBarStatus.stopping.symbol == "music.mic.circle.fill")
    #expect(MenuBarStatus.paused.symbol == "music.mic.circle")
}

@Test func menuBarTitlesAndClock() {
    #expect(MenuBarStatus.ready.title == "Ready")
    #expect(MenuBarStatus.recording.title == "Recording")
    #expect(MenuBarStatus.paused.title == "Paused")
    #expect(MenuBarStatus.saved.title == "Saved")
    #expect(MenuBarStatus.recording.showsClock)
    #expect(MenuBarStatus.paused.showsClock)
    #expect(!MenuBarStatus.ready.showsClock)
    #expect(!MenuBarStatus.saved.showsClock)
}

@Test func ringGlowFollowsTheLevelOnlyWhileRecording() {
    #expect(PodRingGlow.target(.ready, level: 1, reduceMotion: false) == PodRingGlow.idle)
    #expect(PodRingGlow.target(.paused, level: 1, reduceMotion: false) == PodRingGlow.paused)
    #expect(PodRingGlow.target(.recording, level: 0, reduceMotion: false) == PodRingGlow.recordingFloor)
    #expect(PodRingGlow.target(.recording, level: 0.9, reduceMotion: false) == 1)
    #expect(PodRingGlow.target(.recording, level: 7, reduceMotion: false) == 1)
    #expect(PodRingGlow.target(.recording, level: 0.2, reduceMotion: true) == PodRingGlow.steady)
    #expect(PodRingGlow.target(.recording, level: 0, reduceMotion: false) > PodRingGlow.idle)
}

/// Speech (RMS about -36 to -9 dBFS, so level 0.4 to 0.85) uses the ring's whole range, not a narrow band at the top.
@Test func ringGlowSwingsWideWithSpeech() {
    let quietWords = PodRingGlow.target(.recording, level: 0.5, reduceMotion: false)
    let loudWords = PodRingGlow.target(.recording, level: 0.8, reduceMotion: false)
    #expect(loudWords - quietWords > 0.4)
    #expect(PodRingGlow.target(.recording, level: 0.35, reduceMotion: false) == PodRingGlow.recordingFloor)
    #expect(1 - PodRingGlow.recordingFloor >= 0.6)
}

@Test func ringGlowRisesFasterThanItFalls() {
    let up = PodRingGlow.smoothed(0.4, toward: 1) - 0.4
    let down = 0.4 - PodRingGlow.smoothed(0.4, toward: 0)
    #expect(up > down)
    #expect(up >= 0.4, "attack reaches most of a loud word in one reading")
    #expect(down > 0.04, "release still falls, smoothly")
    #expect(PodRingGlow.smoothed(0.6, toward: 0.6) == 0.6)
}

@Test func scanlineFlickerIsBriefAndRare() {
    let samples = stride(from: 0.0, to: 34, by: 0.02).filter { PodRingGlow.flickers(at: $0) }.count
    #expect(samples > 0)
    #expect(Double(samples) / 1700 < 0.05)
}

@Test func qualityPillCyclesStandardHighStudioAndRound() {
    #expect(HQLevel.standard.next == .high)
    #expect(HQLevel.high.next == .studio)
    #expect(HQLevel.studio.next == .standard)
    #expect(HQLevel.load(from: UserDefaults(suiteName: "qualityPillFresh-\(UUID())")!) == .standard)
}
