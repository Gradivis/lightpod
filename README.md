# LightPod

Free and MIT licensed. If it is useful, you can tip for developing it: https://ko-fi.com/dinidh

A macOS recorder and live transcriber for podcasts and interviews. It records you (your microphone) and, in
Interview mode, your guest (the Mac's own audio output, e.g. a video call), each as its own track, and transcribes
both on the Mac in near real time. Nothing leaves the Mac.

## Features

- **One big button** (or Space) to record and stop, with a hero mic whose glow is the level meter: dim blue when
  quiet, blue when healthy (-24 to -9 dBFS peaks), blending into red when hot, red above -3.
- **Just me / Interview.** Just me records only the microphone and never asks for Screen Recording. Interview adds the
  guest from the Mac's audio output via ScreenCaptureKit (no virtual audio driver). Tracks are labelled by source
  (**Me** and **Guest**), not by diarisation.
- **Local transcription** with NVIDIA Parakeet TDT v3 (via FluidAudio, CoreML), with interim text while a phrase is
  still running. Whisper (via WhisperKit) is available for benchmarking.
- **Inputs and quality.** The input menu follows the system default or sticks to a named mic, with hot-plug
  fallback. Mute (M) keeps recording digital silence so every file stays on the session clock. HQ (Just me only):
  High and Studio also keep `Me-HQ.caf`, the mic exactly as the hardware sends it (its own rate, bit depth and
  channels), unprocessed. Studio adds a no-signal check before starting and a clip counter.
- **Pause (P), markers (K)** and a "Too loud" clip warning.
- **Do Not Disturb** during a session, through two bundled Shortcuts (macOS has no public API to set a Focus).
- **Library** of every session, newest first: open the folder, copy the transcript, move to the Trash.
- **Menu bar item** with record, pause, level, mode and HQ, driving the same recorder as the window.

## Sessions on disk

Each session is saved to `~/Library/Application Support/LightPod/Sessions/<yyyy-MM-dd HHmmss>/`:

- `Me.caf`, plus `Guest.caf` in Interview: 16 kHz mono, written as audio arrives and readable without a clean close.
- `transcript.md`: `**[mm:ss] Speaker:** text` lines, rewritten after every finished phrase. Markers appear as
  `**[mm:ss] Marker n**`.
- `markers.txt`: one `hh:mm:ss` per marker.
- At High or Studio, `Me-HQ.caf`; if the mic changes mid-session the master continues in
  `Me-HQ part 2 (from mm-ss).caf` rather than being resampled.

Pauses are left out of every file and the clock, so the tracks and the transcript stay aligned. A recording with
under 10 seconds of audio is moved to the Trash at Stop.

## Requirements

- macOS 27 or later, Apple silicon.
- Swift 6.2 toolchain (Xcode or the command-line tools).
- Microphone permission; Screen Recording permission for Interview mode (LightPod uses it only for the audio output,
  and keeps no picture).

## Build and run

```
swift build                                  # debug build
swift test                                   # unit tests
scripts/install-mac.sh                       # release build, wrapped in LightPod.app, installed in /Applications
```

`scripts/install-mac.sh` never opens the app. It signs with, in order: `$SIGN_IDENTITY`, the first line of
`~/.config/lightpod/sign-identity`, or ad hoc. With a real Apple Development identity, macOS keeps the microphone and
Screen Recording grants across rebuilds; with ad hoc signing it asks again after each rebuild. Build output goes to
`$BUILD_DIR` (default `.build` in the repo). Extra arguments are passed to `swift build`.

Open LightPod from /Applications, not from a terminal, so the permissions attach to LightPod itself. Models download
on first use to `~/Library/Application Support/LightPod/Models`.

If SwiftPM's download of FluidAudio's NemoTextProcessing binary hangs, point `LIGHTPOD_FLUIDAUDIO` at a local
FluidAudio checkout whose `binaryTarget` uses `path:` to the unpacked xcframework:

```
LIGHTPOD_FLUIDAUDIO=/path/to/FluidAudio swift build
```

**Keep `traits: []` on the FluidAudio dependency in `Package.swift`.** FluidAudio's default traits compile in
GPL-licensed eSpeak data (for text-to-speech), which this MIT-licensed app must not ship. LightPod only needs speech
recognition and voice activity detection.

Other scripts:

```
LIGHTPOD_REAL_MIC=1 swift test --filter everyAttachedMicrophone   # opens every plugged-in mic at each HQ rate
scripts/make-icon.sh                                              # packaging/AppIcon.icns
scripts/make-focus-shortcuts.sh                                   # re-signs the Do Not Disturb shortcuts
bench/make-phrases.sh /tmp/lp-phrases                             # renders benchmark phrases
.build/release/lpbench /tmp/lp-phrases ~/Library/Application\ Support/LightPod/Models
.build/release/lpbench devices                                    # what LightPod sees, records nothing
```

## Layout

- `Sources/LightPodCore`: capture (`AudioCapture`), devices (`Devices`, `CoreAudioHardware`), HQ formats and the
  session clock (`Studio`), phrase segmentation (`PhraseSegmenter`), engines (`Transcribers`), files on disk
  (`SessionRecorder`, `SessionLibrary`), Focus (`SessionSetup`), mode and meters (`Recording`), and the glue
  (`LiveTranscript`).
- `Sources/LightPod`: the SwiftUI window, controls, mic guide, library and menu bar item.
- `Sources/lpbench`: engine benchmark over rendered phrases or a real recording.
- `Tests/LightPodCoreTests`: unit tests (device selection with a fake `AudioHardware`, recording, mute, pause,
  markers, HQ parts, library).
- `packaging/`: `Info.plist`, app icon and the two signed Focus shortcuts.

## Benchmark

Release build on an Apple silicon MacBook Pro, ten phrases (2 to 4 s) rendered with two offline macOS voices; time
from a finished phrase to its text, after one warm-up:

| Engine | Median | p90 | Speed (x real time) | WER |
|---|---|---|---|---|
| parakeet-v2 (FluidAudio, CoreML) | 41 ms | 43 ms | 76x | 1.0% |
| **parakeet-v3** (FluidAudio, CoreML) | **38 ms** | **40 ms** | **82x** | **1.0%** |
| whisper-tiny.en (WhisperKit) | 40 ms | 43 ms | 80x | 1.0% |
| whisper-base.en (WhisperKit) | 69 ms | 76 ms | 47x | 1.0% |

Parakeet v3 is the default: fastest, as accurate as the others here, and multilingual. With interim text, first
words appear about 150 ms after the speaker pauses; the final text about 360 ms after they stop.

## Credits and licences

LightPod is MIT-licensed (see `LICENSE`). It builds on:

| Component | Licence | Notes |
|---|---|---|
| NVIDIA Parakeet TDT models (v2, v3) | CC-BY-4.0 | By NVIDIA, used via FluidInference's CoreML conversions. Attribution required. Downloaded at first use, not bundled. |
| OpenAI Whisper models | MIT | Via argmax's CoreML conversions. Downloaded at first use, not bundled. |
| [FluidAudio](https://github.com/FluidInference/FluidAudio) | Apache-2.0 | Built with `traits: []` (see above). |
| [WhisperKit](https://github.com/argmaxinc/WhisperKit) | MIT | |
| swift-transformers, swift-jinja, swift-argument-parser, swift-collections, swift-crypto, swift-asn1 | Apache-2.0 | Transitive dependencies. |
| yyjson | MIT | Transitive dependency. |
