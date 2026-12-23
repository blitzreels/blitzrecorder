import FluidAudio
import CoreML
import Foundation
import WhisperKit

actor LocalTranscriptionEngine: LocalTranscriptionEngineServing {
    struct DownloadRequest: Sendable {
        let model: TranscriptionSpeechModel
        let onUpdate: @Sendable (TranscriptionModelDownloadUpdate) -> Void
    }

    struct TranscribeRequest: Sendable {
        let source: TranscriptionMediaSource
        let model: TranscriptionSpeechModel
        let language: TranscriptionLanguage
        let speakerCount: TranscriptionSpeakerCount
        let onUpdate: @Sendable (TranscriptionEngineUpdate) -> Void
    }

    struct SpeakerFixRequest: Sendable {
        let source: TranscriptionMediaSource
        let speakerCount: TranscriptionSpeakerCount
        let onUpdate: @Sendable (TranscriptionEngineUpdate) -> Void
    }

    private struct DiarizationRequest {
        let tracks: [PreparedTranscriptionTrack]
        let microphone: OfflineDiarizerManager
        let system: OfflineDiarizerManager
        let count: TranscriptionSpeakerCount
        let speech: [CallAudioAnalysis.Track]
        var reportProgress: Bool = true
        let onUpdate: @Sendable (TranscriptionEngineUpdate) -> Void
    }

    private struct SendableBox<Value>: @unchecked Sendable {
        let value: Value
    }

    private struct DiarizationJob: Sendable {
        let index: Int
        let total: Int
        let source: RecordingTranscriptAssembler.WordSource
        let prefix: String
        let samples: [Float]
        let diarizer: SendableBox<OfflineDiarizerManager>
    }

    private struct ManagerRequest {
        let model: TranscriptionSpeechModel
        let speakerCount: TranscriptionSpeakerCount
    }

    private struct WhisperLoadRequest {
        let model: TranscriptionSpeechModel
        let folder: URL
    }

    nonisolated static var workerCount: Int {
        min(4, max(1, ProcessInfo.processInfo.activeProcessorCount / 2))
    }

    var asrManager: AsrManager?
    private var asrModels: AsrModels?
    private var asrWorkerPool: [AsrManager] = []
    var whisperManager: WhisperKit?
    var loadedWhisperModel: TranscriptionSpeechModel?
    private var diarizerModels: OfflineDiarizerModels?
    private var microphoneDiarizers: [TranscriptionSpeakerCount: OfflineDiarizerManager] = [:]
    private var systemDiarizer: OfflineDiarizerManager?
    private var speechDetectorModel: MLModel?
    private var speechDetector: VadManager?
    private var constrainedDiarizers: [Int: OfflineDiarizerManager] = [:]
    let workGate = TranscriptionWorkGate()
    let modelStore = LocalTranscriptionModelStore()
    let audioPreparer = TranscriptionAudioPreparer()
    private let artifactStore = TranscriptArtifactStore()

    func downloadModels(_ request: DownloadRequest) async throws {
        try await workGate.acquire()
        defer { Task { await workGate.release() } }
        try Task.checkCancellation()
        try modelStore.createRootDirectory()
        var downloadedWhisper: URL?
        switch request.model {
        case .parakeet:
            try await ModelHub.download(
                .parakeetV3,
                to: modelStore.rootDirectory,
                variant: ParakeetEncoderPrecision.int8.rawValue,
                progressHandler: { progress in
                    request.onUpdate(TranscriptionModelDownloadUpdate(
                        fractionCompleted: progress.fractionCompleted * 0.65,
                        phase: Self.phaseLabel(progress.phase)
                    ))
                }
            )
            try await loadParakeet()
        case .whisperMedium, .whisperLargeTurbo, .whisperLarge:
            guard let variant = request.model.whisperVariant else { throw LocalTranscriptionError.modelNotInstalled }
            let base = modelStore.whisperDownloadBase(request.model)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            let folder = try await WhisperKit.download(
                variant: variant,
                downloadBase: base,
                progressCallback: { progress in
                    request.onUpdate(TranscriptionModelDownloadUpdate(
                        fractionCompleted: progress.fractionCompleted * 0.65,
                        phase: "Downloading \(request.model.title)"
                    ))
                }
            )
            request.onUpdate(.init(fractionCompleted: 0.65, phase: "Preparing \(request.model.title)"))
            try await loadWhisper(.init(model: request.model, folder: folder))
            downloadedWhisper = folder
        }

        let diarizerModels = try await OfflineDiarizerModels.load(
            from: modelStore.diarizationDirectory,
            progressHandler: { progress in
                request.onUpdate(TranscriptionModelDownloadUpdate(
                    fractionCompleted: 0.65 + progress.fractionCompleted * 0.35,
                    phase: Self.phaseLabel(progress.phase)
                ))
            }
        )
        self.diarizerModels = diarizerModels
        for count in [TranscriptionSpeakerCount.automatic, .two] {
            let microphoneDiarizer = OfflineDiarizerManager(config: Self.microphoneDiarizerConfiguration(count))
            microphoneDiarizer.initialize(models: diarizerModels)
            microphoneDiarizers[count] = microphoneDiarizer
        }
        let systemDiarizer = OfflineDiarizerManager(config: Self.systemDiarizerConfiguration)
        systemDiarizer.initialize(models: diarizerModels)
        self.systemDiarizer = systemDiarizer

        try await ModelHub.download(.vad, to: modelStore.speechDetectionDirectory)
        try modelStore.validateSpeechDetector()
        let vadModel = try Self.loadSpeechDetectorModel(modelStore)
        speechDetectorModel = vadModel
        speechDetector = VadManager(config: VadConfig(defaultThreshold: 0.6), vadModel: vadModel)
        if request.model == .parakeet {
            try modelStore.markInstalled()
        } else if let downloadedWhisper {
            try modelStore.markWhisperInstalled(request.model, at: downloadedWhisper)
        }
        request.onUpdate(TranscriptionModelDownloadUpdate(
            fractionCompleted: 1,
            phase: "Ready"
        ))
    }

    func transcribe(_ request: TranscribeRequest) async throws -> RecordingTranscript {
        try await workGate.acquire()
        defer { Task { await workGate.release() } }
        try Task.checkCancellation()
        request.onUpdate(TranscriptionEngineUpdate(stage: .preparingAudio))
        let prepared = try await preparedCallAudio(request.source)
        defer { for track in prepared.tracks { try? FileManager.default.removeItem(at: track.audioURL) } }
        request.onUpdate(TranscriptionEngineUpdate(stage: .loadingModels))
        let managers = try await loadedManagers(.init(model: request.model, speakerCount: request.speakerCount))
        let detectorBundle = try loadedSpeechDetectorBundle()
        let speech = try await CallAudioAnalysis.analyze(.init(
            tracks: prepared.tracks, intervals: [],
            detector: detectorBundle.detector,
            detectorFactory: detectorBundle.factory
        ))
        let profiles = (try? await SpeakerVoiceStore.shared.profiles()) ?? []
        let vocabulary = TranscriptionVocabulary.prompt(profiles.map(\.name))
        let promptTokens = vocabulary.isEmpty ? nil : managers.whisper?.tokenizer.map {
            Array($0.encode(text: vocabulary).suffix(160))
        }

        let intervals: [DiarizedInterval]
        let tracks: [CallAudioAnalysis.Track]
        let languageCodes: [Int: String]
        var recognitions: [WindowRecognition]

        if speech.count == 1 && request.speakerCount == .automatic {
            // Single-track automatic takes have no inter-track leakage, so run diarization and multi-worker ASR
            // concurrently and only re-decode any windows where diarization finds a speaker change.
            tracks = speech
            languageCodes = try await recognitionLanguages(.init(
                tracks: tracks, requested: request.language, whisper: managers.whisper
            ))
            let diarizationJobs = try await prepareDiarizationJobs(.init(
                tracks: prepared.tracks, microphone: managers.microphone, system: managers.system,
                count: request.speakerCount, speech: speech, reportProgress: false, onUpdate: request.onUpdate
            ))
            let baseWindows = speech[0].decodingWindows
            let initialJobs = baseWindows.map { window in
                WindowRecognitionJob(
                    trackIndex: 0, track: speech[0], window: window,
                    language: languageCodes[0], allowsContextExpansion: true
                )
            }
            async let diarizedTask = Self.runDiarizationJobs(
                diarizationJobs, reportProgress: false, onUpdate: request.onUpdate
            )
            async let recognizedTask = Self.recognizeWindows(.init(
                jobs: initialJobs, model: request.model, promptTokens: promptTokens,
                asrWorkers: managers.asrWorkers, whisper: managers.whisper, onUpdate: request.onUpdate
            ))
            intervals = try await diarizedTask
            recognitions = try await recognizedTask

            let native = CallAudioAnalysis.nativeIntervals(.init(track: speech[0], intervals: intervals))
            if Set(native.map(\.speakerID)).count > 1 {
                var replacementJobs: [WindowRecognitionJob] = []
                var replacementMap: [(baseIndex: Int, count: Int)] = []
                for (baseIndex, baseWindow) in baseWindows.enumerated() {
                    let split = CallAudioAnalysis.splitDecodingWindow(baseWindow, native: native)
                    let needsRedecode = split != [baseWindow] || recognitions[baseIndex].recognized.usedContextExpansion
                    if needsRedecode {
                        replacementMap.append((baseIndex, split.count))
                        for subWindow in split {
                            replacementJobs.append(.init(
                                trackIndex: 0, track: speech[0], window: subWindow,
                                language: languageCodes[0], allowsContextExpansion: false
                            ))
                        }
                    }
                }
                if !replacementJobs.isEmpty {
                    let replacements = try await Self.recognizeWindows(.init(
                        jobs: replacementJobs, model: request.model, promptTokens: promptTokens,
                        asrWorkers: managers.asrWorkers, whisper: managers.whisper, onUpdate: request.onUpdate
                    ))
                    var rebuilt: [WindowRecognition] = []
                    rebuilt.reserveCapacity(recognitions.count + replacements.count)
                    var repCursor = 0
                    var mapCursor = 0
                    for baseIndex in recognitions.indices {
                        if mapCursor < replacementMap.count && replacementMap[mapCursor].baseIndex == baseIndex {
                            let count = replacementMap[mapCursor].count
                            rebuilt.append(contentsOf: replacements[repCursor..<(repCursor + count)])
                            repCursor += count
                            mapCursor += 1
                        } else {
                            rebuilt.append(recognitions[baseIndex])
                        }
                    }
                    recognitions = rebuilt
                }
            }
        } else {
            intervals = try await diarizedIntervals(.init(
                tracks: prepared.tracks, microphone: managers.microphone, system: managers.system,
                count: request.speakerCount, speech: speech, onUpdate: request.onUpdate
            ))
            tracks = CallAudioAnalysis.removingLeakage(.init(tracks: speech, intervals: intervals))
            languageCodes = try await recognitionLanguages(.init(
                tracks: tracks, requested: request.language, whisper: managers.whisper
            ))
            var jobs: [WindowRecognitionJob] = []
            for (index, track) in tracks.enumerated() {
                let decoding = CallAudioAnalysis.DecodingRequest(track: track, intervals: intervals)
                let voices = Set(CallAudioAnalysis.nativeIntervals(decoding).map(\.speakerID)).count
                for window in CallAudioAnalysis.decodingWindows(decoding) {
                    jobs.append(.init(
                        trackIndex: index, track: track, window: window,
                        language: languageCodes[index], allowsContextExpansion: voices <= 1
                    ))
                }
            }
            recognitions = try await Self.recognizeWindows(.init(
                jobs: jobs, model: request.model, promptTokens: promptTokens,
                asrWorkers: managers.asrWorkers, whisper: managers.whisper, onUpdate: request.onUpdate
            ))
        }
        var takeLanguages = Set(languageCodes.values)
        if request.model == .parakeet, !managers.asrWorkers.isEmpty,
           let language = request.language.whisperCode ?? TranscriptionLanguageRepair.dominantLanguage(
               recognitions.map { $0.recognized.words.map(\.text).joined(separator: " ") }
           ) {
            takeLanguages = [language]
            let repair = try await repairingLanguage(.init(
                recognitions: recognitions, tracks: tracks, language: language, asrWorkers: managers.asrWorkers
            ))
            recognitions = repair.recognitions
            CaptureLog.note("Transcription: take language \(language), \(repair.repaired) windows decoded again in it")
        }
        var words = recognitions.flatMap(\.recognized.words)
        var issues = recognitions.flatMap(\.recognized.issues)
        words.sort { $0.startTime < $1.startTime }
        let sources = words.map { $0.source ?? .mixed }
        let recovered = try CallSpeechRecovery.recover(.init(
            tracks: prepared.tracks, words: words, sources: sources, intervals: intervals
        ))
        var assembled = RecordingTranscriptAssembler.assemble(.init(
            mediaPath: prepared.mediaPath, generatedAt: Date(), duration: prepared.duration,
            confidence: Self.average(words.map(\.confidence)), text: "", suggestedTitle: nil,
            words: words, wordSources: recovered.sources, diarizedIntervals: recovered.intervals,
            sourceVoiceLinks: CallAudioAnalysis.voiceLinks(.init(tracks: speech, intervals: intervals)),
            preservesDetectedSpeakers: request.speakerCount == .two
        ))
        assembled.speechRanges = (assembled.speechRanges ?? []) + speech.flatMap(\.windows)
        issues = TranscriptionQuality.confirmedRecognitionIssues(.init(issues: issues, words: assembled.words ?? []))
        issues.append(contentsOf: TranscriptionQuality.speakerIssues(.init(
            transcript: assembled, expectedCount: request.speakerCount == .two ? 2 : nil,
            speechBySource: Self.speechBySource(speech)
        )))
        assembled.quality = .init(pipelineVersion: 2, model: request.model.rawValue,
                                  languages: takeLanguages.sorted(), issues: issues)
        let previous = try? artifactStore.load(from: prepared.artifactLocations.jsonURL)
        let named = previous.map { SpeakerIdentity.preservingNames(.init(transcript: assembled, previous: $0)) }
            ?? assembled
        let transcript = SpeakerIdentity.suggestingNames(.init(transcript: named, profiles: profiles))
        request.onUpdate(.init(stage: .saving))
        try artifactStore.save(.init(transcript: transcript, locations: prepared.artifactLocations))
        return transcript
    }

    private func preparedCallAudio(_ source: TranscriptionMediaSource) async throws -> PreparedTranscriptionAudio {
        let prepared = try await audioPreparer.prepare(source)
        do {
            try CallAudioAnalysis.removingMicrophoneBleed(prepared.tracks)
        } catch {
            for track in prepared.tracks { try? FileManager.default.removeItem(at: track.audioURL) }
            throw error
        }
        return prepared
    }

    nonisolated static func loadSpeechDetectorModel(_ store: LocalTranscriptionModelStore) throws -> MLModel {
        try store.validateSpeechDetector()
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        return try MLModel(contentsOf: store.speechDetectorURL, configuration: configuration)
    }

    nonisolated static func loadSpeechDetector(_ store: LocalTranscriptionModelStore) throws -> VadManager {
        VadManager(config: VadConfig(defaultThreshold: 0.6), vadModel: try loadSpeechDetectorModel(store))
    }

    nonisolated static func loadRecognizer(_ store: LocalTranscriptionModelStore) async throws -> AsrManager {
        try store.validateParakeetModels()
        let asrModels = try await AsrModels.load(from: store.asrDirectory, version: .v3)
        return AsrManager(config: recognitionConfiguration, models: asrModels)
    }

    private func loadedSpeechDetectorBundle() throws -> (detector: VadManager, factory: @Sendable () -> VadManager) {
        let model: MLModel
        if let existingModel = speechDetectorModel {
            model = existingModel
        } else {
            model = try Self.loadSpeechDetectorModel(modelStore)
            speechDetectorModel = model
        }
        let detector: VadManager
        if let existingDetector = speechDetector {
            detector = existingDetector
        } else {
            detector = VadManager(config: VadConfig(defaultThreshold: 0.6), vadModel: model)
            speechDetector = detector
        }
        let boxedModel = SendableBox(value: model)
        return (detector, { VadManager(config: VadConfig(defaultThreshold: 0.6), vadModel: boxedModel.value) })
    }

    private func requireInstalledModel() throws {
        guard TranscriptionSpeechModel.allCases.contains(where: { modelStore.isInstalled($0) }) else {
            throw LocalTranscriptionError.modelNotInstalled
        }
    }

    func reassignSpeakers(_ request: SpeakerFixRequest) async throws -> RecordingTranscript {
        try await workGate.acquire()
        defer { Task { await workGate.release() } }
        try Task.checkCancellation()
        try requireInstalledModel()
        request.onUpdate(TranscriptionEngineUpdate(stage: .preparingAudio))
        let preparedAudio = try await preparedCallAudio(request.source)
        defer {
            for track in preparedAudio.tracks {
                try? FileManager.default.removeItem(at: track.audioURL)
            }
        }
        let transcript = try artifactStore.load(from: preparedAudio.artifactLocations.jsonURL)
        request.onUpdate(TranscriptionEngineUpdate(stage: .loadingModels))
        let diarizers = try await loadedDiarizers(request.speakerCount)
        let detectorBundle = try loadedSpeechDetectorBundle()
        let speech = try await CallAudioAnalysis.analyze(.init(
            tracks: preparedAudio.tracks, intervals: [],
            detector: detectorBundle.detector,
            detectorFactory: detectorBundle.factory
        ))
        let intervals = try await diarizedIntervals(DiarizationRequest(
            tracks: preparedAudio.tracks,
            microphone: diarizers.microphone,
            system: diarizers.system,
            count: request.speakerCount,
            speech: speech,
            onUpdate: request.onUpdate
        ))
        let words = transcript.words ?? []
        let recovered = try CallSpeechRecovery.recover(.init(
            tracks: preparedAudio.tracks,
            words: words,
            sources: zip(words, RecordingTranscriptAssembler.inferredWordSources(.init(
                words: words, intervals: intervals
            ))).map { $0.source ?? $1 },
            intervals: intervals
        ))
        let assembled = try RecordingTranscriptAssembler.reassignSpeakers(.init(
            transcript: transcript, diarizedIntervals: recovered.intervals, recoveredSources: recovered.sources,
            sourceVoiceLinks: CallAudioAnalysis.voiceLinks(.init(tracks: speech, intervals: intervals)),
            preservesDetectedSpeakers: request.speakerCount == .two
        ))
        let profiles = (try? await SpeakerVoiceStore.shared.profiles()) ?? []
        var reassigned = SpeakerIdentity.suggestingNames(.init(transcript: assembled, profiles: profiles))
        let quality = transcript.quality ?? .init(pipelineVersion: 2, model: "legacy", languages: [],
                                                  issues: [.init(kind: .unverifiedSpeech, startTime: 0,
                                                                 endTime: transcript.duration)])
        let keptIssues = quality.issues.filter {
            ![.uncertainSpeaker, .speakerCountMismatch, .similarVoices, .unstableSpeaker].contains($0.kind)
        }
        reassigned.quality = .init(pipelineVersion: quality.pipelineVersion, model: quality.model,
                                   languages: quality.languages,
                                   issues: keptIssues + TranscriptionQuality.speakerIssues(.init(
                                       transcript: reassigned, expectedCount: request.speakerCount == .two ? 2 : nil,
                                       speechBySource: Self.speechBySource(speech)
                                   )))
        request.onUpdate(TranscriptionEngineUpdate(stage: .saving))
        try artifactStore.save(TranscriptArtifactStore.SaveRequest(
            transcript: reassigned,
            locations: preparedAudio.artifactLocations
        ))
        return reassigned
    }

    func detectVoices(_ request: SpeakerFixRequest) async throws -> RecordingTranscript {
        try await workGate.acquire()
        defer { Task { await workGate.release() } }
        try Task.checkCancellation()
        try requireInstalledModel()
        try Task.checkCancellation()
        request.onUpdate(.init(stage: .preparingAudio))
        let prepared = try await preparedCallAudio(request.source)
        defer {
            for track in prepared.tracks { try? FileManager.default.removeItem(at: track.audioURL) }
        }
        try Task.checkCancellation()
        request.onUpdate(.init(stage: .loadingModels))
        let diarizers = try await loadedDiarizers(.automatic)
        let intervals = try await diarizedIntervals(.init(
            tracks: prepared.tracks, microphone: diarizers.microphone, system: diarizers.system,
            count: .automatic, speech: [],
            onUpdate: request.onUpdate
        ))
        try Task.checkCancellation()
        return VoiceDiscoveryAnalysis.transcript(.init(
            intervals: intervals, mediaPath: prepared.mediaPath, duration: prepared.duration
        ))
    }

    private func prepareDiarizationJobs(_ request: DiarizationRequest) async throws -> [DiarizationJob] {
        let mixedTrackCount = request.tracks.filter { $0.source == .mixed }.count
        var mixedIndex = 0
        var jobs: [DiarizationJob] = []
        jobs.reserveCapacity(request.tracks.count)
        for (index, track) in request.tracks.enumerated() {
            try Task.checkCancellation()
            let prefix: String
            var diarizer: OfflineDiarizerManager
            switch track.source {
            case .microphone:
                prefix = RecordingTranscriptAssembler.microphoneSpeakerPrefix
                diarizer = request.microphone
            case .systemAudio:
                prefix = RecordingTranscriptAssembler.systemSpeakerPrefix
                diarizer = request.system
            case .mixed:
                prefix = mixedTrackCount > 1 ? "mix\(mixedIndex)-" : ""
                if mixedIndex > 0 {
                    let extra = OfflineDiarizerManager(config: Self.systemDiarizerConfiguration)
                    extra.initialize(models: try await loadedDiarizerModels())
                    diarizer = extra
                } else {
                    diarizer = request.system
                }
                mixedIndex += 1
            }
            if let count = CallAudioAnalysis.speakerLimit(.init(
                count: request.count, tracks: request.speech, source: track.source
            )) {
                if constrainedDiarizers[count] == nil {
                    let constrained = OfflineDiarizerManager(config: OfflineDiarizerConfig.default.withSpeakers(exactly: count))
                    constrained.initialize(models: try await loadedDiarizerModels())
                    constrainedDiarizers[count] = constrained
                }
                if let constrained = constrainedDiarizers[count] { diarizer = constrained }
            }
            // Reuse samples already loaded in RAM by CallAudioAnalysis instead of re-reading the WAV/CAF from disk.
            let samples: [Float]
            if request.speech.indices.contains(index), request.speech[index].source == track.source {
                samples = request.speech[index].samples
            } else {
                samples = try CallAudioAnalysis.readSamples(track.audioURL)
            }
            jobs.append(.init(
                index: index,
                total: request.tracks.count,
                source: track.source,
                prefix: prefix,
                samples: samples,
                diarizer: SendableBox(value: diarizer)
            ))
        }
        return jobs
    }

    private nonisolated static func runDiarizationJobs(
        _ jobs: [DiarizationJob],
        reportProgress: Bool,
        onUpdate: @escaping @Sendable (TranscriptionEngineUpdate) -> Void
    ) async throws -> [DiarizedInterval] {
        guard !jobs.isEmpty else { return [] }
        if reportProgress {
            onUpdate(TranscriptionEngineUpdate(stage: .diarizing))
        }
        if jobs.count == 1, let job = jobs.first {
            try Task.checkCancellation()
            if reportProgress {
                onUpdate(TranscriptionEngineUpdate(.init(
                    stage: .diarizing, source: job.source, index: job.index, total: job.total
                )))
            }
            do {
                let diarizationResult = try await job.diarizer.value.process(audio: job.samples)
                try Task.checkCancellation()
                return Self.intervals(diarizationResult.segments, prefix: job.prefix)
            } catch OfflineDiarizationError.noSpeechDetected {
                return []
            }
        }
        return try await withThrowingTaskGroup(of: (Int, [DiarizedInterval]).self) { group in
            for job in jobs {
                group.addTask {
                    try Task.checkCancellation()
                    if reportProgress {
                        onUpdate(TranscriptionEngineUpdate(.init(
                            stage: .diarizing, source: job.source, index: job.index, total: job.total
                        )))
                    }
                    do {
                        let diarizationResult = try await job.diarizer.value.process(audio: job.samples)
                        try Task.checkCancellation()
                        return (job.index, Self.intervals(diarizationResult.segments, prefix: job.prefix))
                    } catch OfflineDiarizationError.noSpeechDetected {
                        return (job.index, [])
                    }
                }
            }
            var ordered = [[DiarizedInterval]](repeating: [], count: jobs.count)
            for try await (index, trackIntervals) in group {
                ordered[index] = trackIntervals
            }
            return ordered.flatMap { $0 }
        }
    }

    private func diarizedIntervals(_ request: DiarizationRequest) async throws -> [DiarizedInterval] {
        let jobs = try await prepareDiarizationJobs(request)
        return try await Self.runDiarizationJobs(
            jobs, reportProgress: request.reportProgress, onUpdate: request.onUpdate
        )
    }

    func removeModels(_ model: TranscriptionSpeechModel) async throws {
        try await workGate.acquire()
        defer { Task { await workGate.release() } }
        try Task.checkCancellation()
        switch model {
        case .parakeet:
            asrManager = nil
            asrModels = nil
            asrWorkerPool = []
        case .whisperMedium, .whisperLargeTurbo, .whisperLarge:
            if loadedWhisperModel == model {
                whisperManager = nil
                loadedWhisperModel = nil
            }
        }
        try modelStore.removeModels(model)
        if !TranscriptionSpeechModel.allCases.contains(where: { modelStore.isInstalled($0) }) {
            diarizerModels = nil
            microphoneDiarizers = [:]
            systemDiarizer = nil
            constrainedDiarizers = [:]
            speechDetectorModel = nil
            speechDetector = nil
            try modelStore.removeDiarizationModels()
        }
    }

    private func loadParakeet() async throws {
        try modelStore.validateParakeetModels()
        let models = try await AsrModels.load(from: modelStore.asrDirectory, version: .v3)
        let pool = (0..<Self.workerCount).map { _ in
            AsrManager(config: Self.recognitionConfiguration, models: models)
        }
        asrModels = models
        asrWorkerPool = pool
        asrManager = pool.first
    }

    private func loadWhisper(_ request: WhisperLoadRequest) async throws {
        if loadedWhisperModel != request.model { whisperManager = nil }
        whisperManager = try await WhisperKit(.init(
            modelFolder: request.folder.path,
            tokenizerFolder: request.folder,
            segmentSeeker: CallWhisperSegmentSeeker(),
            load: true,
            download: false
        ))
        loadedWhisperModel = request.model
    }

    private func loadedManagers(_ request: ManagerRequest) async throws -> (
        asr: AsrManager?,
        asrWorkers: [AsrManager],
        whisper: WhisperKit?,
        microphone: OfflineDiarizerManager,
        system: OfflineDiarizerManager
    ) {
        guard modelStore.isInstalled(request.model) else {
            throw LocalTranscriptionError.modelNotInstalled
        }
        if request.model == .parakeet && asrWorkerPool.isEmpty {
            try await loadParakeet()
        }
        if request.model.whisperVariant != nil && loadedWhisperModel != request.model {
            whisperManager = nil
            guard let folder = modelStore.whisperModelFolder(request.model) else {
                throw LocalTranscriptionError.modelNotInstalled
            }
            try await loadWhisper(.init(model: request.model, folder: folder))
        }
        let diarizers = try await loadedDiarizers(request.speakerCount)
        return (asrManager, asrWorkerPool, whisperManager, diarizers.microphone, diarizers.system)
    }

    private func loadedDiarizerModels() async throws -> OfflineDiarizerModels {
        if let diarizerModels { return diarizerModels }
        let models = try await OfflineDiarizerModels.load(from: modelStore.diarizationDirectory)
        diarizerModels = models
        return models
    }

    private func loadedDiarizers(_ speakerCount: TranscriptionSpeakerCount) async throws -> (
        microphone: OfflineDiarizerManager,
        system: OfflineDiarizerManager
    ) {
        if microphoneDiarizers[speakerCount] == nil || systemDiarizer == nil {
            let models = try await loadedDiarizerModels()
            let microphone = OfflineDiarizerManager(
                config: Self.microphoneDiarizerConfiguration(speakerCount)
            )
            microphone.initialize(models: models)
            microphoneDiarizers[speakerCount] = microphone
            if systemDiarizer == nil {
                let system = OfflineDiarizerManager(config: Self.systemDiarizerConfiguration)
                system.initialize(models: models)
                systemDiarizer = system
            }
        }
        guard let microphone = microphoneDiarizers[speakerCount], let systemDiarizer else {
            throw LocalTranscriptionError.modelNotInstalled
        }
        return (microphone, systemDiarizer)
    }

    nonisolated static var recognitionConfiguration: ASRConfig {
        ASRConfig(melChunkContext: false, dualDecodeArbitration: false)
    }

    nonisolated static func microphoneDiarizerConfiguration(
        _ count: TranscriptionSpeakerCount
    ) -> OfflineDiarizerConfig {
        switch count {
        case .automatic: OfflineDiarizerConfig.default.withSpeakers(min: 1, max: 4)
        case .two: OfflineDiarizerConfig.default.withSpeakers(exactly: 2)
        }
    }

    nonisolated static var systemDiarizerConfiguration: OfflineDiarizerConfig {
        OfflineDiarizerConfig.default.withSpeakers(min: 1, max: 8)
    }

    static func intervals(
        _ segments: [TimedSpeakerSegment],
        prefix: String
    ) -> [DiarizedInterval] {
        segments.map { segment in
            DiarizedInterval(
                speakerID: prefix + segment.speakerId,
                startTime: TimeInterval(segment.startTimeSeconds),
                endTime: TimeInterval(segment.endTimeSeconds),
                embedding: segment.embedding
            )
        }
    }

    private static func speechBySource(
        _ speech: [CallAudioAnalysis.Track]
    ) -> [TranscriptWord.Source: [RecordingTranscript.SpeechRange]] {
        Dictionary(grouping: speech, by: \.source).mapValues { $0.flatMap(\.windows) }
    }

    private nonisolated static func phaseLabel(
        _ phase: DownloadPhase
    ) -> String {
        switch phase {
        case .listing:
            return "Checking model files"
        case .downloading(let completedFiles, let totalFiles):
            return "Downloading \(completedFiles) of \(totalFiles)"
        case .compiling:
            return "Preparing model"
        }
    }
}
