import FluidAudio
import Foundation
import WhisperKit

/// Turns one finished phrase of 16 kHz mono audio into text.
public protocol Transcriber: Sendable {
    var name: String { get }
    func transcribe(_ samples: [Float]) async throws -> String
}

public enum Engine: String, CaseIterable, Sendable {
    case parakeetV2 = "parakeet-v2"
    case parakeetV3 = "parakeet-v3"
    case whisperTinyEn = "whisper-tiny.en"
    case whisperBaseEn = "whisper-base.en"

    public func load(modelsDirectory: URL) async throws -> any Transcriber {
        switch self {
        case .parakeetV2: try await ParakeetTranscriber.load(version: .v2, name: rawValue, in: modelsDirectory)
        case .parakeetV3: try await ParakeetTranscriber.load(version: .v3, name: rawValue, in: modelsDirectory)
        case .whisperTinyEn: try await WhisperTranscriber.load(model: "openai_whisper-tiny.en", name: rawValue, in: modelsDirectory)
        case .whisperBaseEn: try await WhisperTranscriber.load(model: "openai_whisper-base.en", name: rawValue, in: modelsDirectory)
        }
    }
}

public final class ParakeetTranscriber: Transcriber {
    public let name: String
    private let manager: AsrManager
    private let decoderLayers: Int

    private init(name: String, manager: AsrManager, decoderLayers: Int) {
        self.name = name
        self.manager = manager
        self.decoderLayers = decoderLayers
    }

    static func load(version: AsrModelVersion, name: String, in directory: URL) async throws -> ParakeetTranscriber {
        let models = try await AsrModels.downloadAndLoad(to: directory.appendingPathComponent(name), version: version)
        let manager = AsrManager(models: models)
        try await manager.loadModels(models)
        return ParakeetTranscriber(name: name, manager: manager, decoderLayers: models.version.decoderLayers)
    }

    public func transcribe(_ samples: [Float]) async throws -> String {
        // A fresh decoder state per phrase: phrases are independent utterances, and per-speaker state would
        // need one manager per speaker.
        var state = TdtDecoderState.make(decoderLayers: decoderLayers)
        return try await manager.transcribe(samples, decoderState: &state).text
    }
}

public final class WhisperTranscriber: Transcriber, @unchecked Sendable {
    public let name: String
    private let pipe: WhisperKit

    private init(name: String, pipe: WhisperKit) {
        self.name = name
        self.pipe = pipe
    }

    static func load(model: String, name: String, in directory: URL) async throws -> WhisperTranscriber {
        let pipe = try await WhisperKit(WhisperKitConfig(model: model, downloadBase: directory, verbose: false, logLevel: .error))
        return WhisperTranscriber(name: name, pipe: pipe)
    }

    public func transcribe(_ samples: [Float]) async throws -> String {
        let options = DecodingOptions(language: "en", temperatureFallbackCount: 0, skipSpecialTokens: true, withoutTimestamps: true)
        let results = try await pipe.transcribe(audioArray: samples, decodeOptions: options)
        return results.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}
