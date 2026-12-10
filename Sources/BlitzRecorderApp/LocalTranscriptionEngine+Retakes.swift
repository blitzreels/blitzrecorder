import FluidAudio
import Foundation
import WhisperKit

extension LocalTranscriptionEngine {
    struct CollapsedRetakeScanRequest: Sendable {
        let source: TranscriptionMediaSource
        let language: TranscriptionLanguage
        let preferredModel: TranscriptionSpeechModel?
        let vocabularyTerms: [String]
    }

    struct CollapsedRetakeScanResult: Sendable {
        let piecesScanned: Int
        let retakes: [Mistake]
    }

    /// Runs an isolated, zero-context chunk transcription pass over the take's microphone/primary audio
    /// to catch retakes that continuous Whisper decoding silently collapsed into one sentence.
    func scanCollapsedRetakes(_ request: CollapsedRetakeScanRequest) async throws -> CollapsedRetakeScanResult {
        try await workGate.acquire()
        defer { Task { await workGate.release() } }
        try Task.checkCancellation()

        let model = try resolveChunkRetakeModel(preferred: request.preferredModel)
        let prepared = try await audioPreparer.prepare(request.source)
        defer {
            for track in prepared.tracks {
                try? FileManager.default.removeItem(at: track.audioURL)
            }
        }
        guard let primaryTrack = prepared.tracks.first(where: { $0.source == .microphone }) ?? prepared.tracks.first else {
            return .init(piecesScanned: 0, retakes: [])
        }
        let samples = try CallAudioAnalysis.readSamples(primaryTrack.audioURL)
        let pieces = ChunkedRetakeDetector.speechPieces(samples: samples)
        guard pieces.count >= 2 else {
            return .init(piecesScanned: pieces.count, retakes: [])
        }

        let managers = try await loadedChunkManagers(model: model)
        let languageCode: String? = if let explicit = request.language.whisperCode {
            explicit
        } else if let whisper = managers.whisper {
            try? await whisper.detectLangauge(audioArray: Array(samples.prefix(16_000 * 30))).language
        } else {
            nil
        }

        let vocabulary = TranscriptionVocabulary.prompt(request.vocabularyTerms)
        let promptTokens = vocabulary.isEmpty ? nil : managers.whisper?.tokenizer.map {
            Array($0.encode(text: vocabulary).suffix(120))
        }

        var transcribed: [ChunkedRetakeDetector.TranscribedPiece] = []
        transcribed.reserveCapacity(pieces.count)

        for piece in pieces {
            try Task.checkCancellation()
            let startSample = max(0, min(samples.count, Int((piece.start * ChunkedRetakeDetector.defaultSampleRate).rounded())))
            let endSample = max(startSample, min(samples.count, Int((piece.end * ChunkedRetakeDetector.defaultSampleRate).rounded())))
            guard endSample - startSample >= 320 else { continue }
            let slice = Array(samples[startSample..<endSample])
            let text = try await transcribeIsolatedPiece(
                samples: slice,
                model: model,
                language: languageCode,
                promptTokens: promptTokens,
                asr: managers.asr,
                whisper: managers.whisper
            )
            transcribed.append(.init(start: piece.start, end: piece.end, text: text))
        }

        let retakes = ChunkedRetakeDetector.detect(pieces: transcribed)
        return .init(piecesScanned: pieces.count, retakes: retakes)
    }

    private func resolveChunkRetakeModel(preferred: TranscriptionSpeechModel?) throws -> TranscriptionSpeechModel {
        let candidates: [TranscriptionSpeechModel] = [
            preferred,
            .whisperLargeTurbo,
            .whisperLarge,
            .whisperMedium,
            .parakeet,
        ].compactMap { $0 }
        for candidate in candidates where modelStore.isInstalled(candidate) {
            return candidate
        }
        throw LocalTranscriptionError.modelNotInstalled
    }

    private func loadedChunkManagers(model: TranscriptionSpeechModel) async throws -> (asr: AsrManager?, whisper: WhisperKit?) {
        if model == .parakeet {
            if asrManager == nil {
                asrManager = try await Self.loadRecognizer(modelStore)
            }
            return (asrManager, nil)
        }
        if loadedWhisperModel != model || whisperManager == nil {
            guard let folder = modelStore.whisperModelFolder(model) else {
                throw LocalTranscriptionError.modelNotInstalled
            }
            whisperManager = nil
            whisperManager = try await WhisperKit(.init(
                modelFolder: folder.path,
                tokenizerFolder: folder,
                segmentSeeker: CallWhisperSegmentSeeker(),
                load: true,
                download: false
            ))
            loadedWhisperModel = model
        }
        return (nil, whisperManager)
    }

    private func transcribeIsolatedPiece(
        samples: [Float],
        model: TranscriptionSpeechModel,
        language: String?,
        promptTokens: [Int]?,
        asr: AsrManager?,
        whisper: WhisperKit?
    ) async throws -> String {
        if model == .parakeet {
            guard let asr else { throw LocalTranscriptionError.modelNotInstalled }
            var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
            let minimum = ASRConstants.minimumRequiredSamples(forSampleRate: 16_000)
            let padded = samples.count < minimum
                ? samples + [Float](repeating: 0, count: minimum - samples.count)
                : samples
            let result = try await asr.transcribe(
                padded,
                decoderState: &state,
                language: language.flatMap(Language.init(rawValue:))
            )
            return Self.words(result.tokenTimings ?? []).map(\.text).joined(separator: " ")
        }
        guard let whisper else { throw LocalTranscriptionError.modelNotInstalled }
        let results = try await whisper.transcribe(
            audioArray: samples,
            decodeOptions: DecodingOptions(
                task: .transcribe,
                language: language,
                temperatureFallbackCount: 0,
                detectLanguage: language == nil,
                skipSpecialTokens: true,
                withoutTimestamps: true,
                wordTimestamps: false,
                windowClipTime: 0,
                promptTokens: promptTokens,
                suppressBlank: true,
                concurrentWorkerCount: 1
            )
        )
        return results
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
