import Foundation

/// One cut of the live stream: the phrase so far (`isFinal == false`, to show interim text) or the finished phrase.
/// Every event for one phrase shares its `id`, and later events hold more audio than earlier ones.
public struct PhraseEvent: Sendable {
    public let id: Int
    public let samples: [Float]
    public let isFinal: Bool
}

/// Cuts a live 16 kHz mono stream into phrases on short silences, so each phrase can be transcribed as soon as
/// the speaker pauses. Energy-based: good enough for a headset mic and clean system audio; swap for Silero VAD
/// (FluidAudio has one) if room noise breaks it.
///
/// Interim cuts: one as soon as the speaker has been quiet for `silenceToPartial` (so the words land well before
/// the 300 ms that closes the phrase), and one every `partialEvery` of growth while he keeps talking.
public struct PhraseSegmenter {
    public static let sampleRate = 16_000

    var threshold: Float = 0.01
    var silenceToEnd = Int(0.30 * Double(sampleRate))
    var silenceToPartial = Int(0.10 * Double(sampleRate))
    var partialEvery = Int(0.50 * Double(sampleRate))
    var maxPhrase = 12 * sampleRate
    var minSpeech = Int(0.25 * Double(sampleRate))

    private var phrase: [Float] = []
    private var speechSamples = 0
    private var silentRun = 0
    private var lastPartialAt = 0
    private var nextID = 0

    public init() {}

    /// Feeds samples; returns the interim and finished phrases cut inside them, in order.
    public mutating func append(_ samples: [Float]) -> [PhraseEvent] {
        var events: [PhraseEvent] = []
        let frame = 320
        var i = 0
        while i < samples.count {
            let chunk = samples[i ..< min(i + frame, samples.count)]
            let rms = (chunk.reduce(0) { $0 + $1 * $1 } / Float(chunk.count)).squareRoot()
            let voiced = rms > threshold
            if voiced || !phrase.isEmpty { phrase.append(contentsOf: chunk) }
            if voiced { speechSamples += chunk.count; silentRun = 0 } else if !phrase.isEmpty { silentRun += chunk.count }
            if !phrase.isEmpty && (silentRun >= silenceToEnd || phrase.count >= maxPhrase) {
                if speechSamples >= minSpeech { events.append(PhraseEvent(id: nextID, samples: phrase, isFinal: true)) }
                nextID += 1
                phrase = []; speechSamples = 0; silentRun = 0; lastPartialAt = 0
            } else if speechSamples >= minSpeech && phrase.count > lastPartialAt {
                let justPaused = silentRun >= silenceToPartial && silentRun - chunk.count < silenceToPartial
                if justPaused || (voiced && phrase.count - lastPartialAt >= partialEvery) {
                    events.append(PhraseEvent(id: nextID, samples: phrase, isFinal: false))
                    lastPartialAt = phrase.count
                }
            }
            i += frame
        }
        return events
    }
}
